import CoreData
import XCTest
@testable import Greenhouse

/// What Siri says: when to water a plant, marking it watered, and what needs water today.
final class SiriAnswersTests: XCTestCase {
    private let now = day(2026, 12, 2) // a Wednesday
    private let locale = Locale(identifier: "en_US")

    @discardableResult
    private func hoya(_ store: TestStore, nickname: String? = nil, acquired: Date? = nil, waterEvery: Int = 7) -> Plant {
        store.plant("hoya-carnosa", nickname: nickname, acquired: acquired ?? now, waterEvery: waterEvery)
    }

    private func when(_ plant: Plant, viewer: String? = nil) -> String {
        SiriAnswers.whenToWater(plant, viewer: viewer, now: now, locale: locale)
    }

    // MARK: When do I water

    func testUpcomingSaysDaysAndWeekday() {
        let store = TestStore()
        let plant = hoya(store, acquired: day(2026, 11, 29)) // due Dec 6, a Sunday
        XCTAssertEqual(when(plant), "Water the \(plant.displayName) in 4 days, on Sunday.")
    }

    func testTodayTomorrowAndFarOff() {
        let store = TestStore()
        let today = hoya(store, acquired: day(2026, 11, 25))
        XCTAssertTrue(when(today).hasPrefix("Water the \(today.displayName) today."))
        let tomorrow = hoya(store, acquired: day(2026, 11, 26))
        XCTAssertTrue(when(tomorrow).hasPrefix("Water the \(tomorrow.displayName) tomorrow."))
        let farOff = hoya(store, acquired: now, waterEvery: 12)
        XCTAssertTrue(when(farOff).contains("in 12 days, on December 14."), when(farOff))
    }

    func testOverdue() {
        let store = TestStore()
        let one = hoya(store, acquired: day(2026, 11, 24))
        XCTAssertTrue(when(one).hasPrefix("The \(one.displayName)'s water was due 1 day ago."), when(one))
        let three = hoya(store, acquired: day(2026, 11, 22))
        XCTAssertTrue(when(three).hasPrefix("The \(three.displayName)'s water was due 3 days ago."), when(three))
    }

    func testNicknameIsSaidWithoutThe() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 29))
        XCTAssertEqual(when(plant), "Water Holly in 4 days, on Sunday.")
    }

    func testWaterGrownSaysChangeWater() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 29))
        GrowMedium.apply(.water, to: plant)
        XCTAssertTrue(when(plant).hasPrefix("Change Holly's water in 4 days"), when(plant))
        let overdue = hoya(store, nickname: "Pip", acquired: day(2026, 11, 20))
        GrowMedium.apply(.water, to: overdue)
        XCTAssertTrue(when(overdue).hasPrefix("Pip's water change was due 5 days ago."), when(overdue))
    }

    func testSnoozeCounts() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 22)) // overdue
        plant.wateringTask!.snoozedUntil = day(2026, 12, 4)
        XCTAssertEqual(when(plant), "Water Holly in 2 days, on Friday.")
    }

    func testMentionsLastWatered() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 1))
        CareSchedule.markDone(plant.wateringTask!, by: "Sam", at: day(2026, 11, 29), household: store.household,
                              context: store.context, persistence: store.persistence)
        XCTAssertEqual(when(plant, viewer: "Alex"), "Water Holly in 4 days, on Sunday. Sam watered it 3 days ago.")
        XCTAssertEqual(when(plant, viewer: "Sam"), "Water Holly in 4 days, on Sunday. You watered it 3 days ago.")
    }

    func testNoSchedule() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly")
        plant.wateringTask!.isArchived = true
        XCTAssertEqual(when(plant), "Holly doesn't have a watering schedule yet. You can add one on its page in Greenhouse.")
    }

    // MARK: Mark watered

    private func mark(_ plant: Plant, _ store: TestStore, by name: String = "Alex") -> SiriAnswers.MarkOutcome {
        SiriAnswers.markWatered(plant, by: name, now: now, locale: locale, household: store.household,
                                context: store.context, persistence: store.persistence)
    }

    func testMarkWateredLogsAndSaysWhatsNext() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 20))
        let outcome = mark(plant, store)
        XCTAssertTrue(outcome.logged)
        XCTAssertEqual(outcome.dialog, "Done, Holly is watered. Next time is in 7 days, on Wednesday.")
        XCTAssertEqual(plant.wateringTask?.lastLog?.doneBy, "Alex")
        XCTAssertEqual(CareSchedule.status(of: plant.wateringTask!, now: now), .upcoming(days: 7))
    }

    func testMarkWateredTwiceInADayDoesNotLogAgain() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 20))
        XCTAssertTrue(mark(plant, store, by: "Sam").logged)
        let again = mark(plant, store, by: "Alex")
        XCTAssertFalse(again.logged)
        XCTAssertEqual(again.dialog, "Sam already watered Holly today.")
        XCTAssertEqual(mark(plant, store, by: "Sam").dialog, "You already watered Holly today.")
        XCTAssertEqual(plant.wateringTask?.logs?.count, 1)
    }

    func testMarkWateredClearsASnooze() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 20))
        plant.wateringTask!.snoozedUntil = day(2026, 12, 5)
        XCTAssertTrue(mark(plant, store).logged)
        XCTAssertNil(plant.wateringTask?.snoozedUntil)
    }

    func testMarkWaterChanged() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly", acquired: day(2026, 11, 20))
        GrowMedium.apply(.water, to: plant)
        XCTAssertTrue(mark(plant, store).dialog.hasPrefix("Done, Holly's water is changed."), mark(plant, store).dialog)
    }

    func testMarkWithNoScheduleLogsNothing() {
        let store = TestStore()
        let plant = hoya(store, nickname: "Holly")
        plant.wateringTask!.isArchived = true
        let outcome = mark(plant, store)
        XCTAssertFalse(outcome.logged)
        XCTAssertTrue(outcome.dialog.hasPrefix("Holly doesn't have a watering schedule yet."))
    }

    // MARK: What needs water today

    private func today(_ store: TestStore) -> String {
        SiriAnswers.needsWaterToday(in: store.household, now: now, locale: locale)
    }

    func testNeedsWaterListsOverdueFirst() {
        let store = TestStore()
        hoya(store, nickname: "Bea", acquired: day(2026, 11, 25)) // today
        hoya(store, nickname: "Ada", acquired: day(2026, 11, 29)) // not due
        hoya(store, nickname: "Cy", acquired: day(2026, 11, 22)) // overdue
        let tasks = SiriAnswers.wateringTasks(in: store.household)
        let due = SiriAnswers.plantsNeedingWater(in: tasks + tasks, now: now)
        XCTAssertEqual(due.map { $0.plant.displayName }, ["Cy", "Bea"])
        XCTAssertEqual(due.map { $0.overdueDays }, [3, 0])
        XCTAssertEqual(today(store), "2 plants need water today: Cy and Bea. Cy has been waiting a bit.")
    }

    func testOnePlantAndAllOverdue() {
        let store = TestStore()
        hoya(store, nickname: "Cy", acquired: day(2026, 11, 22))
        XCTAssertEqual(today(store), "1 plant needs water today: Cy. It's been waiting a bit.")
        hoya(store, nickname: "Di", acquired: day(2026, 11, 21))
        XCTAssertEqual(today(store), "2 plants need water today: Di and Cy. They've both been waiting a bit.")
    }

    func testNothingDueSaysWhatsNext() {
        let store = TestStore()
        hoya(store, nickname: "Ada", acquired: day(2026, 11, 29))
        hoya(store, nickname: "Bea", acquired: day(2026, 11, 26))
        XCTAssertEqual(today(store), "Nothing needs water today. Next up is Bea, tomorrow.")
    }

    func testNoPlantsAtAll() {
        XCTAssertEqual(today(TestStore()), "Nothing needs water today.")
    }

    func testRetiredPlantsAreLeftOut() {
        let store = TestStore()
        let gone = hoya(store, nickname: "Cy", acquired: day(2026, 11, 22))
        gone.statusValue = .stapled
        XCTAssertEqual(today(store), "Nothing needs water today.")
    }
}
