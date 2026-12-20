import XCTest
@testable import NutrilinCore

final class SharedStoreTests: XCTestCase {
    private var previousDefaults: UserDefaults!
    private var previousOutboxDefaults: UserDefaults!
    private var previousFolder: URL!
    private var suite = ""

    override func setUpWithError() throws {
        previousDefaults = SharedStore.defaults; previousOutboxDefaults = Outbox.defaults; previousFolder = Outbox.folder
        suite = "snapshot-test-\(UUID().uuidString)"
        SharedStore.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        Outbox.defaults = SharedStore.defaults
        Outbox.folder = FileManager.default.temporaryDirectory.appending(path: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: Outbox.folder)
        SharedStore.defaults.removePersistentDomain(forName: suite)
        SharedStore.defaults = previousDefaults; Outbox.defaults = previousOutboxDefaults; Outbox.folder = previousFolder
    }

    func testWidgetUsesRawSnapshotPlusLocalEntriesWithoutPersistingOverlay() throws {
        let date = DayFormat.day(Date())
        SharedStore.save(summary: LocalRecords.empty(date))
        try Outbox.add(PendingOp(kind: .create(EntryInput(kind: .comida, title: "Tacos", kcal: 500, source: "manual"))))
        try Outbox.add(PendingOp(kind: .create(EntryInput(kind: .agua, title: "Agua", waterMl: 250, source: "atajo"))))
        for _ in 0..<2 {
            XCTAssertEqual(SharedStore.localSnapshot.kcal, 500)
            XCTAssertEqual(SharedStore.localSnapshot.waterMl, 250)
        }
        XCTAssertEqual(SharedStore.cachedSummary(.day)?.value.totals.kcal, 0)
        XCTAssertEqual(SharedStore.loadSnapshot()?.waterMl, 0)
    }

    func testOldWidgetSnapshotStillWorksBeforeOpeningUpdatedApp() throws {
        SharedStore.save(SharedStore.Snapshot(day: DayFormat.day(Date()), kcal: 1000, foodKcal: 1000, alcoholKcal: 0,
                                              drinks: 0, waterMl: 500, updatedAt: Date()))
        try Outbox.add(PendingOp(kind: .create(EntryInput(kind: .agua, title: "Agua", waterMl: 250, source: "atajo"))))
        XCTAssertEqual(SharedStore.localSnapshot.kcal, 1000)
        XCTAssertEqual(SharedStore.localSnapshot.waterMl, 750)
    }

    func testPeriodUsesAcknowledgedRevisionsRelativeToItsOwnSnapshot() throws {
        let date = DayFormat.day(Date())
        var input = EntryInput(kind: .comida, title: "Tacos", kcal: 500, source: "manual")
        var first = input.localEntry; first.revision = 1
        var week = LocalRecords.day(nil, date: date, confirmed: [first], pending: [])
        week.period = .week
        SharedStore.save(summary: week, fetchedAt: Date(timeIntervalSince1970: 15))
        input.kcal = 650
        var edited = input.localEntry; edited.revision = 2
        try Outbox.change {
            $0.confirmed = [first, edited]
            $0.acknowledgedAt = [first.receiptKey: Date(timeIntervalSince1970: 10), edited.receiptKey: Date(timeIntervalSince1970: 20)]
        }
        XCTAssertEqual(SharedStore.localSummary(.week)?.totals.kcal, 650)
        XCTAssertEqual(SharedStore.localSummary(.week)?.totals.entries, 1)
        // Una lectura más nueva puede mostrar que se borró en otro dispositivo.
        SharedStore.save(summary: LocalRecords.empty(date), fetchedAt: Date(timeIntervalSince1970: 30))
        XCTAssertEqual(SharedStore.localDay().totals.kcal, 0)
    }

    func testWeightStaysLocalWhileHealthUploadWaits() throws {
        try Outbox.add(PendingOp(kind: .health([HealthDay(date: DayFormat.day(Date()), weightKg: 79.5)])))
        XCTAssertEqual(SharedStore.localDay().health.weightKg, 79.5)
        XCTAssertEqual(SharedStore.localDay().totals.kcal, 0)
    }

    func testMidnightWidgetIncludesEntriesCapturedForTomorrow() throws {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let input = EntryInput(kind: .agua, title: "Agua", at: tomorrow, waterMl: 250, source: "manual")
        try Outbox.add(PendingOp(kind: .create(input)))
        XCTAssertEqual(SharedStore.localSnapshot.waterMl, 0)
        XCTAssertEqual(SharedStore.snapshot(for: input.date).waterMl, 250)
    }

    func testCachedPeriodStillWorksWithAnotherDayInTheSameRange() {
        let date = DayFormat.day(Date())
        let tomorrow = DayFormat.day(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        var week = LocalRecords.empty(date)
        week.period = .week; week.end = tomorrow
        SharedStore.save(summary: week)
        XCTAssertEqual(SharedStore.cachedSummary(.week, day: tomorrow)?.value, week)
        XCTAssertNil(SharedStore.cachedSummary(.day, day: tomorrow))
    }
}
