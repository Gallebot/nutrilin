import Foundation
import XCTest
@testable import NutrilinCore

final class CoreTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json")))
    }

    // Los fixtures los genera el backend real (backend/tools/export_contract.py), así el contrato JSON no se desalinea.
    func testDecodesDaySummary() throws {
        let s = try JSON.decoder.decode(Summary.self, from: fixture("summary_day"))
        XCTAssertEqual(s.period, .day)
        XCTAssertEqual(s.totals.kcal, 950)
        XCTAssertEqual(s.totals.drinks, 2)
        XCTAssertEqual(s.health.burnedKcal, 2200)
        XCTAssertEqual(s.entries?.count, 3)
        XCTAssertEqual(s.entries?.first?.meal, .desayuno)
        XCTAssertEqual(s.entries?.first?.proteinG, 22)
    }

    func testDecodesYearSummary() throws {
        let s = try JSON.decoder.decode(Summary.self, from: fixture("summary_year"))
        XCTAssertEqual(s.series.count, 12)
        XCTAssertEqual(s.series[8].alcoholDays, 1)
        XCTAssertNotNil(s.series[8].kcalAvg)
    }

    func testDecodesProposalAndPage() throws {
        let p = try JSON.decoder.decode(Proposal.self, from: fixture("proposal_drink"))
        XCTAssertEqual(p.kind, .alcohol)
        XCTAssertEqual(p.drinks, 2)
        XCTAssertEqual(p.kcal, 440)
        let page = try JSON.decoder.decode(EntryPage.self, from: fixture("changes"))
        XCTAssertTrue(page.items.contains { $0.deleted })
        XCTAssertNotNil(page.cursor)
        _ = try JSON.decoder.decode(ServerStatus.self, from: fixture("status"))
    }

    func testProposalQuickAnswersAndErrors() throws {
        // Servidor anterior: sin `answers`.
        XCTAssertNil(try JSON.decoder.decode(Proposal.self, from: fixture("proposal_drink")).answers)
        let json = Data(#"{"title":"Tacos","kind":"comida","items":[],"kcal":450,"question":"¿Maíz o harina?","answers":["De maíz","De harina"]}"#.utf8)
        let url = URL(string: "https://server.test/api/v1/estimate")!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let p: Proposal = try APIClient.decode(json, ok)
        XCTAssertEqual(p.answers, ["De maíz", "De harina"])
        let aiError = Data(#"{"error":{"code":"ai_error","message":"Gemini no respondió."}}"#.utf8)
        let bad = HTTPURLResponse(url: url, statusCode: 502, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try APIClient.decode(aiError, bad) as Proposal) { XCTAssertEqual($0 as? APIError, .ai("Gemini no respondió.")) }
        // La petición para la sesión en segundo plano lleva el cuerpo aparte y el token.
        let (request, body) = try APIClient(baseURL: URL(string: "https://server.test")!, token: "t")
            .estimateRequest(photo: Data([0xFF, 0xD8]), text: "tacos", meal: .cena, kind: .comida)
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")!.hasPrefix("multipart/form-data; boundary="))
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("name=\"meal\"\r\n\r\ncena"))
    }

    func testEncodesSnakeCaseInput() throws {
        let input = EntryInput(uid: "abc12345", kind: .agua, title: "Agua", at: Date(timeIntervalSince1970: 0), waterMl: 250, source: "atajo")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSON.encoder.encode(input)) as? [String: Any])
        XCTAssertEqual(json["water_ml"] as? Int, 250)
        XCTAssertNil(json["kcal"])  // los nulos se omiten
        XCTAssertNil(json["photo_id"])
    }

    func testProposalToInputKeepsAlcoholFields() throws {
        let p = try JSON.decoder.decode(Proposal.self, from: fixture("proposal_drink"))
        let input = EntryInput(proposal: p, at: Date(), meal: .cena, source: "texto")
        XCTAssertEqual(input.kind, .alcohol)
        XCTAssertNil(input.meal)
        XCTAssertEqual(input.drinks, 2)
    }

    func testServerAddress() {
        XCTAssertNoThrow(try ServerAddress.parse("https://my-server.example.ts.net:8443"))
        XCTAssertThrowsError(try ServerAddress.parse("https://server.test/ruta"))
        XCTAssertThrowsError(try ServerAddress.parse("http://server.test"))
    }

    func testMealScheduleFromServer() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Mexico_City")!
        func at(_ h: Int) -> Date { c.date(from: DateComponents(year: 2026, month: 9, day: 28, hour: h))! }
        // Los horarios del fixture los generó el servidor real: el predeterminado del iPhone debe coincidir hora por hora.
        let server = try XCTUnwrap(JSON.decoder.decode(ServerStatus.self, from: fixture("status")).mealSchedule)
        for hour in 0..<24 {
            XCTAssertEqual(Meal.forTime(at(hour), calendar: c, schedule: server),
                           Meal.forTime(at(hour), calendar: c, schedule: .standard), "hora \(hour)")
        }
        XCTAssertEqual([7, 11, 15, 21, 2].map { Meal.forTime(at($0), calendar: c, schedule: server) },
                       [.desayuno, .almuerzo, .comida, .cena, .colacion])
        // Si el servidor cambia un horario, el iPhone lo sigue.
        var custom = server
        custom.windows[0].endHour = 12
        XCTAssertEqual(Meal.forTime(at(11), calendar: c, schedule: custom), .desayuno)
    }

    func testFormatting() {
        XCTAssertEqual(Num.drinks(2), "2")
        XCTAssertEqual(Num.drinks(1.5), "1.5")
        XCTAssertEqual(Num.hours(425), "7 h 05")
        XCTAssertEqual(Num.liters(1500), "1.5 L")
        XCTAssertEqual(Num.signed(-300), "-300")
    }
}

final class OutboxTests: XCTestCase {
    func testQueueKeepsOrderAndRemovesPhotoWithItsOp() throws {
        let previousDefaults = Outbox.defaults, previousFolder = Outbox.folder
        let suite = "outbox-test-\(UUID().uuidString)"
        Outbox.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Outbox.folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: Outbox.folder)
            Outbox.defaults = previousDefaults; Outbox.folder = previousFolder
        }

        let water = PendingOp(kind: .create(EntryInput(kind: .agua, title: "Agua", waterMl: 250, source: "atajo")))
        let photo = try XCTUnwrap(try Outbox.savePhoto(Data([0xFF, 0xD8])))
        let meal = PendingOp(kind: .estimate(text: "", kind: .comida, meal: .cena, at: Date(), photo: photo, source: "foto", autoSave: false))
        try Outbox.add(water); try Outbox.add(meal)

        let loaded = Outbox.load()
        XCTAssertEqual(loaded.map(\.id), [water.id, meal.id])
        XCTAssertEqual(loaded[1].title, "Foto de comida")
        XCTAssertFalse(loaded[1].awaitsConfirmation)
        XCTAssertNotNil(Outbox.photo(photo))

        try Outbox.remove(meal.id)
        XCTAssertEqual(Outbox.load().map(\.id), [water.id])
        XCTAssertNil(Outbox.photo(photo))
    }
}
