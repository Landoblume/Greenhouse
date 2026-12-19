import CoreData
import XCTest
@testable import Greenhouse

final class CareDriftTests: XCTestCase {
    private let now = day(2026, 11, 18)

    private func task(_ store: TestStore, gaps: [Int], count: Int = 7, unit: IntervalUnit = .day) -> CareTask {
        let task = CareSchedule.makeTask(name: "Fertilize", count: count, unit: unit, firstDue: now,
                                         plants: [], household: store.household, context: store.context,
                                         persistence: store.persistence)
        var date = now
        for gap in [0] + gaps {
            date = Calendar.current.date(byAdding: .day, value: -gap, to: date)!
            CareSchedule.markDone(task, by: "", at: date, household: store.household,
                                  context: store.context, persistence: store.persistence)
        }
        return task
    }

    func testNeedsThreeDistinctGapsOnOneSide() {
        let store = TestStore()
        for gaps in [[12], [12, 12], [12, 0, 12], [12, 12, 7], [12, 12, 6]] {
            XCTAssertNil(CareDrift.suggestion(for: task(store, gaps: gaps), now: now))
        }
        let recent = task(store, gaps: [12, 11, 12, 4])
        XCTAssertEqual(CareDrift.suggestion(for: recent, now: now)?.days, 12)
        XCTAssertNil(CareDrift.suggestion(for: recent, now: day(2026, 11, 17)))
    }

    func testBothThresholdsBeforeRounding() {
        let store = TestStore()
        XCTAssertNil(CareDrift.suggestion(for: task(store, gaps: [9, 9, 8]), now: now))
        XCTAssertNil(CareDrift.suggestion(for: task(store, gaps: [12, 12, 12], count: 11), now: now))
        XCTAssertNil(CareDrift.suggestion(for: task(store, gaps: [13, 13, 13], count: 11), now: now))
        XCTAssertEqual(CareDrift.suggestion(for: task(store, gaps: [8, 8, 8], count: 10), now: now)?.days, 8)
    }

    func testUnits() {
        let store = TestStore()
        for (unit, gap) in [(IntervalUnit.week, 10), (.month, 40)] {
            let reminder = task(store, gaps: [gap, gap, gap], count: 1, unit: unit)
            XCTAssertEqual(CareDrift.suggestion(for: reminder, now: now)?.days, gap)
        }
        XCTAssertNil(CareDrift.suggestion(for: task(store, gaps: [12, 12, 12], unit: .once), now: now))
    }

    func testKeepPausesThreeCompletionsAndNeverIsPerTask() {
        let store = TestStore()
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminder = task(store, gaps: [12, 12, 12])
        DriftPreferences.keep(reminder, defaults: defaults)
        for n in 1...3 {
            XCTAssertFalse(DriftPreferences.shouldAsk(reminder, defaults: defaults))
            CareSchedule.markDone(reminder, by: "", at: day(2026, 11, 18 + n), household: store.household,
                                  context: store.context, persistence: store.persistence)
        }
        XCTAssertTrue(DriftPreferences.shouldAsk(reminder, defaults: defaults))
        DriftPreferences.neverAsk(reminder, defaults: defaults)
        XCTAssertFalse(DriftPreferences.shouldAsk(reminder, defaults: UserDefaults(suiteName: suite)!))
        XCTAssertTrue(DriftPreferences.shouldAsk(task(store, gaps: []), defaults: defaults))
    }

    func testSnoozeEndsAtStartOfTargetDay() {
        let store = TestStore()
        let reminder = task(store, gaps: [])
        XCTAssertFalse(CareSchedule.isSnoozed(reminder, now: now))
        reminder.snoozedUntil = day(2026, 11, 19)
        XCTAssertTrue(CareSchedule.isSnoozed(reminder, now: now))
        XCTAssertEqual(WateringChip.make(for: reminder, medium: .soil, now: now)?.shortLabel, "Snoozed")
        let morning = day(2026, 11, 19, hour: 1)
        XCTAssertFalse(CareSchedule.isSnoozed(reminder, now: morning))
        XCTAssertEqual(WateringChip.make(for: reminder, medium: .soil, now: morning)?.tone, .due)
    }
}
