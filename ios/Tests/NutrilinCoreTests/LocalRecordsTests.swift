import XCTest
@testable import NutrilinCore

final class LocalRecordsTests: XCTestCase {
    func testKnownEntriesCountButUnconfirmedEstimatesDoNot() {
        let at = Date()
        let food = EntryInput(kind: .comida, meal: .comida, title: "Tacos", at: at, kcal: 500, source: "manual")
        let water = EntryInput(kind: .agua, title: "Agua", at: at, waterMl: 250, source: "atajo")
        let estimate = PendingOp(kind: .estimate(text: "Cena", kind: .comida, meal: .cena, at: at,
                                                photo: nil, source: "texto", autoSave: false))
        let summary = LocalRecords.day(nil, date: food.date, confirmed: [], pending: [
            PendingOp(kind: .create(food)), PendingOp(kind: .create(water)), estimate,
        ])
        XCTAssertEqual(summary.totals.kcal, 500)
        XCTAssertEqual(summary.totals.waterMl, 250)
        XCTAssertEqual(summary.entries?.count, 2)
    }

    func testOverlayDeduplicatesAndAppliesEditsAndDeletes() {
        var input = EntryInput(kind: .comida, meal: .comida, title: "Tacos", kcal: 500, source: "manual")
        let entry = input.localEntry
        var base = LocalRecords.day(nil, date: input.date, confirmed: [entry], pending: [])
        input.kcal = 650
        let edited = PendingOp(kind: .update(input, revision: entry.revision))
        base = LocalRecords.day(base, date: input.date, confirmed: [entry], pending: [edited])
        XCTAssertEqual(base.totals.kcal, 650)
        XCTAssertEqual(base.entries?.count, 1)
        let deleted = PendingOp(kind: .delete(uid: entry.uid, title: entry.title, revision: entry.revision))
        XCTAssertEqual(LocalRecords.day(base, date: input.date, confirmed: [], pending: [deleted]).totals.kcal, 0)
    }

    func testFreshServerSnapshotCanRemoveAnAcknowledgedEntry() {
        let input = EntryInput(kind: .comida, title: "Tacos", kcal: 500, source: "manual")
        let ack = Date(timeIntervalSince1970: 10)
        let fresh = LocalRecords.day(nil, date: input.date, confirmed: [], pending: [])
        let result = LocalRecords.day(fresh, date: input.date, confirmed: [input.localEntry], pending: [],
                                      cachedAt: ack.addingTimeInterval(1), acknowledgedAt: [input.uid: ack])
        XCTAssertEqual(result.totals.kcal, 0)
    }

    func testMovingAnEntryRemovesItFromOldDayAndKeepsRevisionForOfflineEdits() {
        var input = EntryInput(kind: .comida, title: "Tacos", kcal: 500, source: "manual")
        let oldDay = input.date
        var entry = input.localEntry; entry.revision = 4
        let base = LocalRecords.day(nil, date: oldDay, confirmed: [entry], pending: [])
        input.date = "2020-01-01"
        let op = PendingOp(kind: .update(input, revision: 4))
        XCTAssertEqual(LocalRecords.day(base, date: oldDay, confirmed: [], pending: [op]).totals.kcal, 0)
        let moved = LocalRecords.day(nil, date: input.date, confirmed: [], pending: [op])
        XCTAssertEqual(moved.entries?.first?.revision, 4)
    }

    func testPeriodIncludesLocalFoodAlcoholAndWaterOnlyOnce() {
        let date = DayFormat.day(Date())
        var week = LocalRecords.empty(date)
        week.period = .week
        let inputs = [EntryInput(kind: .comida, title: "Tacos", kcal: 500, source: "manual"),
                      EntryInput(kind: .alcohol, title: "Cerveza", kcal: 150, drinks: 1, source: "manual"),
                      EntryInput(kind: .agua, title: "Agua", waterMl: 250, source: "atajo")]
        let ops = inputs.map { PendingOp(kind: .create($0)) }
        let local = LocalRecords.day(nil, date: date, confirmed: [], pending: ops)
        let result = LocalRecords.period(week, baseline: [], local: [local])
        XCTAssertEqual(result.totals.kcal, 650)
        XCTAssertEqual(result.totals.waterMl, 250)
        XCTAssertEqual(result.alcoholDates, [date])
        XCTAssertEqual(result.loggedDays, 1)
        XCTAssertEqual(LocalRecords.period(result, baseline: [local], local: [local]).totals.kcal, 650)
    }
}
