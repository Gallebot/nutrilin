import XCTest
@testable import NutrilinCore

private final class SyncProtocol: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.respond(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SyncTests: XCTestCase {
    private var suite = ""
    private var previousFolder: URL!
    private var previousDefaults: UserDefaults!
    private var client: APIClient!

    override func setUpWithError() throws {
        previousFolder = Outbox.folder; previousDefaults = Outbox.defaults
        suite = "sync-test-\(UUID().uuidString)"
        Outbox.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Outbox.folder = FileManager.default.temporaryDirectory.appending(path: suite)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SyncProtocol.self]
        client = APIClient(baseURL: URL(string: "https://server.test")!, session: URLSession(configuration: config))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: Outbox.folder)
        Outbox.defaults.removePersistentDomain(forName: suite)
        Outbox.folder = previousFolder; Outbox.defaults = previousDefaults
        SyncProtocol.respond = nil
    }

    private func food(_ uid: String) -> EntryInput {
        EntryInput(uid: uid, kind: .comida, meal: .comida, title: uid, kcal: 500, source: "manual")
    }
    private func saved(_ input: EntryInput, revision: Int = 1) throws -> Data {
        var entry = input.localEntry; entry.revision = revision; entry.changeSeq = revision
        return try JSON.encoder.encode(entry)
    }

    func testNetworkFailureStopsInOrderAndRetryKeepsIdentity() async throws {
        let first = PendingOp(kind: .create(food("first")))
        let second = PendingOp(kind: .create(food("second")))
        try Outbox.add(first); try Outbox.add(second)
        var keys: [String] = []
        SyncProtocol.respond = { request in
            keys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
            throw URLError(.networkConnectionLost)
        }
        do { try await Outbox.sync(client: client); XCTFail("Se esperaba fallo de red") }
        catch { XCTAssertEqual(error as? APIError, .connection) }
        XCTAssertEqual(Outbox.load().map(\.id), [first.id, second.id])
        XCTAssertTrue(Outbox.load().allSatisfy { $0.error == nil })
        let firstJSON = try saved(food("first")), secondJSON = try saved(food("second"))
        var calls = 0
        SyncProtocol.respond = { request in
            keys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
            calls += 1
            return (200, calls == 1 ? firstJSON : secondJSON)
        }
        try await Outbox.sync(client: client)
        XCTAssertEqual(keys, [first.id.uuidString, first.id.uuidString, second.id.uuidString])
        XCTAssertTrue(Outbox.load().isEmpty)
        XCTAssertEqual(try Outbox.read().confirmed.map(\.uid), ["first", "second"])
    }

    func testValidationBlocksDependentsButContinuesUnrelatedEntries() async throws {
        let input = food("bad")
        try Outbox.add(PendingOp(kind: .create(input)))
        try Outbox.add(PendingOp(kind: .update(input, revision: 0)))
        try Outbox.add(PendingOp(kind: .create(food("good"))))
        let goodJSON = try saved(food("good"))
        var calls = 0
        SyncProtocol.respond = { _ in calls += 1; return calls == 1 ? (422, Data()) : (200, goodJSON) }
        try await Outbox.sync(client: client)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(Outbox.load().count, 2)
        XCTAssertNotNil(Outbox.load()[0].error)
        XCTAssertNil(Outbox.load()[1].error)
    }

    func testUnauthorizedAndTransientServerFailuresKeepQueue() async throws {
        let op = PendingOp(kind: .create(food("first")))
        try Outbox.add(op)
        for status in [401, 429, 500, 502] {
            SyncProtocol.respond = { _ in (status, Data()) }
            do { try await Outbox.sync(client: client); XCTFail("Se esperaba error") } catch {}
            XCTAssertEqual(Outbox.load().map(\.id), [op.id])
            XCTAssertNil(Outbox.load()[0].error)
        }
    }

    func testAutoSavePersistsProposalAsCreateBeforeRetry() async throws {
        let op = PendingOp(kind: .estimate(text: "Tacos", kind: .comida, meal: .comida, at: Date(), photo: nil, source: "atajo", autoSave: true))
        try Outbox.add(op)
        let proposal = Data(#"{"title":"Tacos","kind":"comida","items":[],"kcal":500}"#.utf8)
        var estimates = 0
        SyncProtocol.respond = { request in
            if request.url!.path.hasSuffix("estimate") { estimates += 1; return (200, proposal) }
            throw URLError(.timedOut)
        }
        do { try await Outbox.sync(client: client); XCTFail("Se esperaba error") } catch {}
        guard case .create(let input) = try XCTUnwrap(Outbox.load().first).kind else { return XCTFail("Falta creación persistida") }
        XCTAssertEqual(input.uid, op.id.uuidString)
        let entry = try saved(input)
        SyncProtocol.respond = { _ in (200, entry) }
        try await Outbox.sync(client: client)
        XCTAssertEqual(estimates, 1)
        XCTAssertTrue(Outbox.load().isEmpty)
    }

    func testConfirmationIsAtomicAndUsesSameUID() throws {
        let proposal = try JSON.decoder.decode(Proposal.self, from: Data(#"{"title":"Tacos","kind":"comida","items":[],"kcal":500}"#.utf8))
        let op = PendingOp(kind: .estimate(text: "Tacos", kind: .comida, meal: .comida, at: Date(), photo: nil, source: "texto", autoSave: false), proposal: proposal)
        try Outbox.add(op)
        let input = EntryInput(proposal: proposal, at: Date(), meal: .comida, source: "texto")
        try Outbox.confirm(op.id, input: input); try Outbox.confirm(op.id, input: input)
        XCTAssertEqual(Outbox.load().count, 1)
        guard case .create(let saved) = Outbox.load()[0].kind else { return XCTFail("No se convirtió") }
        XCTAssertEqual(saved.uid, op.id.uuidString)
    }

    func testLegacyMigrationAndCorruptFileCannotBeOverwritten() throws {
        let op = PendingOp(kind: .create(food("legacy")))
        Outbox.defaults.set(try JSONEncoder().encode([op]), forKey: "outbox")
        XCTAssertEqual(try Outbox.read().ops.map(\.id), [op.id])
        try Outbox.add(PendingOp(kind: .create(food("new"))))
        XCTAssertEqual(try Outbox.read().ops.count, 2)
        let url = Outbox.folder.appending(path: "queue.json")
        try Data("corrupt".utf8).write(to: url)
        XCTAssertThrowsError(try Outbox.add(op))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "corrupt")
    }

    func testConcurrentLocalWritersKeepEveryOperation() throws {
        let ops = (0..<30).map { PendingOp(kind: .create(food(String($0)))) }
        DispatchQueue.concurrentPerform(iterations: ops.count) { try! Outbox.add(ops[$0]) }
        XCTAssertEqual(Set(Outbox.load().map(\.id)), Set(ops.map(\.id)))
    }

    func testPingUsesShortTimeoutAndAnyHTTPResponse() async {
        SyncProtocol.respond = { request in
            XCTAssertEqual(request.url?.path, "/login")
            XCTAssertEqual(request.timeoutInterval, 5)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (401, Data())
        }
        let reachable = await client.reachable()
        XCTAssertTrue(reachable)
        SyncProtocol.respond = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await client.reachable()
        XCTAssertFalse(offline)
    }

    func testConcurrentSyncHasOnlyOneSender() async throws {
        let input = food("one")
        try Outbox.add(PendingOp(kind: .create(input)))
        let started = expectation(description: "Primer envío iniciado")
        let gate = DispatchSemaphore(value: 0)
        let response = try saved(input)
        var requests = 0
        SyncProtocol.respond = { _ in
            requests += 1; started.fulfill()
            gate.wait()
            return (200, response)
        }
        let first = Task { try await Outbox.sync(client: client) }
        await fulfillment(of: [started], timeout: 3)
        do { try await Outbox.sync(client: client) } catch { gate.signal(); throw error }
        gate.signal()
        try await first.value
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(Outbox.load().isEmpty)
    }

    func testQueuedEditsAndDeleteUseRevisionFromPreviousAcknowledgement() async throws {
        var input = food("edited")
        try Outbox.add(PendingOp(kind: .create(input)))
        input.kcal = 650
        try Outbox.add(PendingOp(kind: .update(input, revision: 0)))
        try Outbox.add(PendingOp(kind: .delete(uid: input.uid, title: input.title, revision: 0)))
        let created = try saved(food("edited")), updated = try saved(input, revision: 2)
        var tombstone = input.localEntry; tombstone.revision = 3; tombstone.deleted = true
        let deleted = try JSON.encoder.encode(tombstone)
        SyncProtocol.respond = { request in
            switch request.httpMethod {
            case "POST": return (200, created)
            case "PATCH":
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"1\"")
                return (200, updated)
            default:
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"2\"")
                return (200, deleted)
            }
        }
        try await Outbox.sync(client: client)
        XCTAssertTrue(Outbox.load().isEmpty)
        XCTAssertEqual(try Outbox.read().confirmed.map(\.revision), [1, 2, 3])
    }

    func testManualEstimateWaitsForConfirmationAndAssistantAnswerIsPersisted() async throws {
        let estimate = PendingOp(kind: .estimate(text: "Tacos", kind: .comida, meal: .comida, at: Date(), photo: nil, source: "texto", autoSave: false))
        let question = PendingOp(kind: .question(text: "¿Qué comí?", history: []))
        try Outbox.add(estimate); try Outbox.add(question)
        var requests = 0
        SyncProtocol.respond = { request in
            requests += 1
            if request.url!.path.hasSuffix("estimate") { return (200, Data(#"{"title":"Tacos","kind":"comida","items":[],"kcal":500}"#.utf8)) }
            return (200, Data(#"{"answer":"Tacos.","model":"Gemini"}"#.utf8))
        }
        try await Outbox.sync(client: client)
        try await Outbox.sync(client: client)
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(Outbox.load()[0].awaitsConfirmation)
        XCTAssertEqual(Outbox.load()[1].answer?.text, "Tacos.")
    }

    func testConfirmedWeightSurvivesFailureToDownloadNextSnapshot() async throws {
        let date = DayFormat.day(Date())
        try Outbox.add(PendingOp(kind: .health([HealthDay(date: date, weightKg: 79.5)])))
        SyncProtocol.respond = { _ in (200, Data(#"{"saved":1}"#.utf8)) }
        try await Outbox.sync(client: client)
        let state = try Outbox.read()
        XCTAssertTrue(state.ops.isEmpty)
        XCTAssertEqual(LocalRecords.day(nil, date: date, confirmed: [], pending: [], health: state.confirmedHealth ?? []).health.weightKg, 79.5)
    }

    func testEditingRejectedCreateReplacesBlockedChangesWithFreshAttempt() throws {
        var input = food("rejected")
        let rejected = PendingOp(kind: .create(input), error: "Revisa el nombre")
        try Outbox.add(rejected)
        try Outbox.add(PendingOp(kind: .update(input, revision: 0)))
        input.title = "Nombre corregido"
        try Outbox.edit(input, revision: 0)
        XCTAssertEqual(Outbox.load().count, 1)
        XCTAssertNotEqual(Outbox.load()[0].id, rejected.id)
        XCTAssertNil(Outbox.load()[0].error)
        guard case .create(let corrected) = Outbox.load()[0].kind else { return XCTFail("Se perdió la creación") }
        XCTAssertEqual(corrected.uid, input.uid)
        XCTAssertEqual(corrected.title, "Nombre corregido")
    }

    func testMissingConfirmationCannotClaimItSaved() throws {
        XCTAssertThrowsError(try Outbox.confirm(UUID(), input: food("missing")))
        XCTAssertTrue(Outbox.load().isEmpty)
    }
}
