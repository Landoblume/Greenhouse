import CoreData
import XCTest
@testable import Greenhouse

/// The household snapshot the assistant answers from: grounded in the same
/// numbers the app shows, and private.
final class AssistantSnapshotTests: XCTestCase {
    private let now = day(2026, 12, 2) // a Wednesday
    private let locale = Locale(identifier: "en_US")
    private let me = "Pat Fakename"
    private let partner = "Robin Testerly"

    private func json(_ snapshot: AssistantSnapshot) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: snapshot.encoded())
    }

    private func names(_ refs: [String], _ table: RefTable, _ store: TestStore) -> [String] {
        refs.map { table.plant($0, in: store.context)?.displayName ?? "?" }
    }

    // MARK: #53 AC1: needs water today == Siri

    func testNeedsWaterTodayMatchesSiri() {
        let store = TestStore()
        store.plant(nickname: "Mossy", acquired: day(2026, 11, 22))   // due Nov 29: 3 days overdue
        store.plant(nickname: "Bean", acquired: day(2026, 11, 25))    // due today
        let pickle = store.plant(nickname: "Pickle", acquired: day(2026, 11, 24)) // 1 day overdue
        GrowMedium.apply(.water, to: pickle)
        store.plant(nickname: "Spike", acquired: day(2026, 11, 30))   // in 5 days
        let fern = store.plant(nickname: "Fern", acquired: day(2026, 11, 20)) // overdue, but watered today
        CareSchedule.markDone(fern.wateringTask!, by: me, at: now, household: store.household,
                              context: store.context, persistence: store.persistence)
        let snoozed = store.plant(nickname: "Snoozy", acquired: day(2026, 11, 20)) // overdue, but snoozed
        CareSchedule.snooze(snoozed.wateringTask!, days: 3, now: now)
        store.save()

        let refs = RefTable()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        let due = names(snapshot.needsWaterToday, refs, store)
        XCTAssertEqual(due, ["Mossy", "Pickle", "Bean"])

        // Siri's sentence names exactly these plants, in this order.
        let siri = SiriAnswers.needsWaterToday(in: store.household, now: now, locale: locale)
        let formatter = ListFormatter()
        formatter.locale = locale
        let joined = formatter.string(from: due) ?? ""
        XCTAssertTrue(siri.hasPrefix("\(due.count) plants need water today: \(joined)."), siri)
    }

    func testNothingNeedsWaterMatchesSiri() {
        let store = TestStore()
        store.plant(nickname: "Spike", acquired: day(2026, 11, 30))
        let refs = RefTable()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        XCTAssertEqual(snapshot.needsWaterToday, [])
        XCTAssertTrue(SiriAnswers.needsWaterToday(in: store.household, now: now, locale: locale).hasPrefix("Nothing needs water today."))
    }

    func testCombinedWateringListsEachPlantOnce() {
        let store = TestStore()
        let a = store.plant(nickname: "Alpha", acquired: day(2026, 11, 22))
        let b = store.plant(nickname: "Beta", acquired: day(2026, 11, 30))
        // One reminder for both, due today: both need water, each once.
        b.wateringTask!.isArchived = true
        a.wateringTask!.mutableSetValue(forKey: "plants").add(b)
        store.save()
        let refs = RefTable()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        XCTAssertEqual(names(snapshot.needsWaterToday, refs, store), ["Alpha", "Beta"])
        XCTAssertTrue(SiriAnswers.needsWaterToday(in: store.household, now: now, locale: locale)
            .hasPrefix("2 plants need water today: Alpha and Beta."))
    }

    // MARK: #53 AC2: medium and intervals

    func testCarriesMediumAndIntervals() {
        let store = TestStore()
        let plant = store.plant(nickname: "Pebble", acquired: day(2026, 11, 28), waterEvery: 10)
        GrowMedium.apply(.leca, to: plant)
        CareSchedule.makeTask(name: "Fertilize", count: 2, unit: .month, firstDue: day(2026, 12, 20),
                              plants: [plant], household: store.household, context: store.context, persistence: store.persistence)
        store.save()

        let snapshot = json(AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now))
        let info = snapshot["plants"]?.array?.first
        XCTAssertEqual(info?["medium"], "leca")
        XCTAssertEqual(info?["name"], "Pebble")
        XCTAssertEqual(info?["species"], "Aloe vera")
        let tasks = info?["tasks"]?.array ?? []
        XCTAssertEqual(tasks.count, 2)
        let water = tasks.first { $0["is_watering"] == true }
        XCTAssertEqual(water?["every"], "10 day")
        XCTAssertEqual(water?["name"], "Change water")
        XCTAssertEqual(water?["next_due"], "2026-12-08")
        XCTAssertEqual(water?["status"], "in 6 days")
        let fertilize = tasks.first { $0["is_watering"] == false }
        XCTAssertEqual(fertilize?["every"], "2 month")
        XCTAssertEqual(fertilize?["name"], "Fertilize")
        XCTAssertEqual(snapshot["today"], "2026-12-02")
        XCTAssertEqual(snapshot["weekday"], "Wednesday")
        XCTAssertEqual(snapshot["season"], "winter")
    }

    func testOpenProjectsAndHouseholdTasks() {
        let store = TestStore()
        let plant = store.plant(nickname: "Fig", acquired: now)
        let project = Plans.addProject(title: "Paint the shelf", notes: nil, targetDate: nil, plants: [plant], collection: nil,
                                       household: store.household, context: store.context, persistence: store.persistence)
        Plans.updateDetails(project, budget: 40, place: nil, link: nil)
        Plans.addItem(.step, title: "Sand it", to: project, household: store.household, context: store.context, persistence: store.persistence)
        Plans.addItem(.supply, title: "Paint", cost: 12, to: project, household: store.household, context: store.context, persistence: store.persistence)
        let done = Plans.addProject(title: "Old one", notes: nil, targetDate: nil, plants: [], collection: nil,
                                    household: store.household, context: store.context, persistence: store.persistence)
        Plans.setDone(done, true)
        CareSchedule.makeTask(name: "Clean the grow lights", count: 1, unit: .month, firstDue: day(2026, 12, 10),
                              plants: [], household: store.household, context: store.context, persistence: store.persistence)
        store.save()

        let refs = RefTable()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        XCTAssertEqual(snapshot.openProjects.count, 1)
        let info = snapshot.openProjects[0]
        XCTAssertEqual(info.title, "Paint the shelf")
        XCTAssertEqual(info.plantRefs, [refs.ref(for: plant)])
        XCTAssertEqual(info.budget, 40)
        XCTAssertEqual(info.suppliesCost, 12)
        XCTAssertEqual(info.stepsTotal, 1)
        XCTAssertEqual(refs.project(info.ref, in: store.context), project)
        XCTAssertEqual(snapshot.householdTasks.map(\.name), ["Clean the grow lights"])
        XCTAssertEqual(snapshot.householdTasks.first?.every, "1 month")
    }

    // MARK: #53 AC5: privacy

    func testSnapshotHasNoNamesOrZip() {
        let store = TestStore()
        store.household.zip = "84101"
        store.household.hardinessZone = "7b"
        let mine = store.plant(nickname: "Mossy", acquired: day(2026, 11, 20))
        let theirs = store.plant(nickname: "Bean", acquired: day(2026, 11, 20))
        CareSchedule.markDone(mine.wateringTask!, by: me, at: day(2026, 11, 30), household: store.household,
                              context: store.context, persistence: store.persistence)
        CareSchedule.markDone(theirs.wateringTask!, by: partner, at: day(2026, 12, 1), household: store.household,
                              context: store.context, persistence: store.persistence)
        mine.notes = "Robin Testerly gave me this"
        mine.location = "Pat Fakename's desk"
        store.save()

        let refs = RefTable()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        let text = String(data: snapshot.encoded(), encoding: .utf8)!
        for secret in ["84101", "Pat", "Fakename", "Robin", "Testerly", "Test\""] {
            XCTAssertFalse(text.contains(secret), "snapshot leaks \(secret): \(text)")
        }
        XCTAssertTrue(text.contains("\"last_by\":\"you\""), text)
        XCTAssertTrue(text.contains("\"last_by\":\"partner\""), text)
        XCTAssertEqual(snapshot.hardinessZone, "7b")

        // care_history says you/partner too.
        let context = ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                                  now: now, calendar: .current, myName: me)
        for plant in [mine, theirs] {
            let result = try! ReadTools.careHistory.run(["plant_ref": .string(refs.ref(for: plant))], refs, context).get()
            XCTAssertFalse(result.contains("Fakename") || result.contains("Testerly"), result)
            XCTAssertTrue(result.contains(plant == mine ? "\"by\":\"you\"" : "\"by\":\"partner\""), result)
        }
    }

    func testWhoIsYouOrPartner() {
        XCTAssertEqual(AssistantSnapshot.who(" pat fakename ", myName: "Pat Fakename"), "you")
        XCTAssertEqual(AssistantSnapshot.who("Robin", myName: "Pat"), "partner")
        XCTAssertEqual(AssistantSnapshot.who("Robin", myName: nil), "partner")
        XCTAssertNil(AssistantSnapshot.who("  ", myName: "Pat"))
        XCTAssertNil(AssistantSnapshot.who(nil, myName: "Pat"))
    }

    func testBigHouseholdIsTrimmedUnderTheLimit() {
        let store = TestStore()
        for index in 0..<160 {
            // A few are overdue for water; the rest aren't due yet.
            let plant = store.plant(nickname: "Plant number \(index) with a long nickname",
                                    acquired: index % 50 == 0 ? day(2026, 11, 20) : now)
            CareSchedule.makeTask(name: "Mist the leaves and check underneath for pests", count: 3, unit: .day, firstDue: now,
                                  plants: [plant], household: store.household, context: store.context, persistence: store.persistence)
        }
        store.save()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now)
        XCTAssertLessThanOrEqual(snapshot.encoded().count, AssistantSnapshot.maxBytes)
        XCTAssertEqual(snapshot.truncated, true)
        // Plants that need water are never the ones dropped.
        let kept = Set(snapshot.plants.map(\.ref))
        XCTAssertTrue(snapshot.needsWaterToday.allSatisfy(kept.contains))
    }

    // MARK: care_history

    func testCareHistoryGapsAndErrors() throws {
        let store = TestStore()
        let plant = store.plant(nickname: "Mossy", acquired: day(2026, 11, 1))
        for date in [day(2026, 11, 10), day(2026, 11, 17), day(2026, 11, 26)] {
            CareSchedule.markDone(plant.wateringTask!, by: me, at: date, household: store.household,
                                  context: store.context, persistence: store.persistence)
        }
        store.save()
        let refs = RefTable()
        _ = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        let context = ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                                  now: now, calendar: .current, myName: me)

        let text = try ReadTools.careHistory.run(["plant_ref": .string(refs.ref(for: plant))], refs, context).get()
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let recent = result["tasks"]?.array?.first?["recent"]?.array ?? []
        XCTAssertEqual(recent.map { $0["date"]?.string }, ["2026-11-26", "2026-11-17", "2026-11-10"])
        XCTAssertEqual(recent.map { $0["days_since_previous"]?.int }, [9, 7, nil])

        switch ReadTools.careHistory.run(["plant_ref": "p42"], refs, context) {
        case .failure(let error): XCTAssertTrue(error.message.contains("p42"), error.message)
        case .success: XCTFail("unknown ref should be an error")
        }
        switch ReadTools.careHistory.run([:], refs, context) {
        case .failure(let error): XCTAssertTrue(error.message.contains("plant_ref"), error.message)
        case .success: XCTFail("missing ref should be an error")
        }
    }

    // MARK: 1.7.1: snooze status and kept original timing

    private func firstTask(_ snapshot: AssistantSnapshot, _ name: String) -> AssistantSnapshot.TaskInfo? {
        snapshot.plants.first { $0.name == name }?.tasks.first
    }

    func testSnoozedTaskCarriesOriginalDueAndDaysPushed() {
        let store = TestStore()
        let future = store.plant(nickname: "Future", acquired: day(2026, 11, 30), waterEvery: 7) // due Dec 7 (a Monday)
        CareSchedule.snooze(future.wateringTask!, days: 3, now: now)
        let overdue = store.plant(nickname: "Overdue", acquired: day(2026, 11, 20), waterEvery: 7) // due Nov 27
        CareSchedule.snooze(overdue.wateringTask!, days: 3, now: now) // from today: Dec 5
        store.plant(nickname: "Plain", acquired: day(2026, 11, 30), waterEvery: 7)
        store.save()

        let snapshot = AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now)
        let a = firstTask(snapshot, "Future")
        XCTAssertEqual(a?.nextDue, "2026-12-10")
        XCTAssertEqual(a?.originalDue, "2026-12-07")
        XCTAssertEqual(a?.originalDueWeekday, "Mon")
        XCTAssertNil(a?.snoozedWhileOverdue)
        XCTAssertEqual(a?.snoozedDays, 3)
        XCTAssertEqual(a?.snoozedUntil, "2026-12-10")
        let b = firstTask(snapshot, "Overdue")
        XCTAssertEqual(b?.originalDue, "2026-11-27")
        XCTAssertEqual(b?.originalDueWeekday, "Fri")
        XCTAssertEqual(b?.snoozedWhileOverdue, true)
        XCTAssertEqual(b?.snoozedDays, 8)
        let c = firstTask(snapshot, "Plain")
        XCTAssertNil(c?.originalDue)
        XCTAssertNil(c?.originalDueWeekday)
        XCTAssertNil(c?.snoozedWhileOverdue)
        XCTAssertNil(c?.snoozedDays)
        XCTAssertNil(c?.keptOriginalTiming)

        let text = String(data: snapshot.encoded(), encoding: .utf8)!
        XCTAssertTrue(text.contains("\"original_due\":\"2026-12-07\""), text)
        XCTAssertTrue(text.contains("\"snoozed_days\":3"), text)
        XCTAssertTrue(text.contains("\"original_due_weekday\":\"Mon\""), text)
        XCTAssertTrue(text.contains("\"snoozed_while_overdue\":true"), text)
    }

    func testSnoozeAfterKeepingOriginalTimingReportsThatDate() {
        let store = TestStore()
        let plant = store.plant(nickname: "Kept", acquired: day(2026, 11, 30), waterEvery: 7)
        plant.wateringTask!.dueOverride = day(2026, 12, 4)
        CareSchedule.snooze(plant.wateringTask!, days: 2, now: now)
        store.save()
        let task = firstTask(AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now), "Kept")
        XCTAssertEqual(task?.keptOriginalTiming, true)
        XCTAssertEqual(task?.originalDue, "2026-12-04")
        XCTAssertEqual(task?.snoozedDays, 2)
    }

    func testKeptOriginalTimingIsFlagged() {
        let store = TestStore()
        let plant = store.plant(nickname: "Kept", acquired: day(2026, 11, 30), waterEvery: 7)
        store.plant(nickname: "Auto", acquired: day(2026, 11, 30), waterEvery: 7)
        plant.wateringTask!.dueOverride = day(2026, 12, 4)
        store.save()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now)
        let hand = firstTask(snapshot, "Kept")
        XCTAssertEqual(hand?.keptOriginalTiming, true)
        XCTAssertEqual(hand?.nextDue, "2026-12-04")
        XCTAssertNil(hand?.snoozedDays)
        XCTAssertNil(firstTask(snapshot, "Auto")?.keptOriginalTiming)
        XCTAssertTrue(String(data: snapshot.encoded(), encoding: .utf8)!.contains("\"kept_original_timing\":true"))
    }

    // MARK: 1.7.1: real recent gaps

    func testRecentGapsAndAverage() {
        let store = TestStore()
        let plant = store.plant(nickname: "Hoya", acquired: day(2026, 9, 1), waterEvery: 7)
        // Seven waterings: gaps (newest first) 20, 19, 18, 20, 19, 21; only the last 5 count.
        var date = day(2026, 7, 1)
        for gap in [21, 19, 20, 18, 19, 20] {
            CareSchedule.markDone(plant.wateringTask!, by: me, at: date, household: store.household,
                                  context: store.context, persistence: store.persistence)
            date = Calendar.current.date(byAdding: .day, value: gap, to: date)!
        }
        CareSchedule.markDone(plant.wateringTask!, by: me, at: date, household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()

        let task = firstTask(AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now), "Hoya")
        XCTAssertEqual(task?.recentGapsDays, [20, 19, 18, 20, 19])
        XCTAssertEqual(task?.averageGapDays, 19.2)
    }

    func testGapsWithNoOrOneLog() {
        let store = TestStore()
        store.plant(nickname: "Never", acquired: day(2026, 11, 30), waterEvery: 7)
        let once = store.plant(nickname: "Once", acquired: day(2026, 11, 1), waterEvery: 7)
        CareSchedule.markDone(once.wateringTask!, by: me, at: day(2026, 11, 10), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()
        let snapshot = AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now)
        for name in ["Never", "Once"] {
            let task = firstTask(snapshot, name)
            XCTAssertNil(task?.recentGapsDays, name)
            XCTAssertNil(task?.averageGapDays, name)
        }
        let text = String(data: snapshot.encoded(), encoding: .utf8)!
        XCTAssertFalse(text.contains("recent_gaps_days"), text)
    }

    func testSameDayLogsDoNotMakeZeroGaps() {
        let store = TestStore()
        let plant = store.plant(nickname: "Twice", acquired: day(2026, 11, 1), waterEvery: 7)
        for date in [day(2026, 11, 10), day(2026, 11, 17), day(2026, 11, 17), day(2026, 11, 24)] {
            CareSchedule.markDone(plant.wateringTask!, by: me, at: date, household: store.household,
                                  context: store.context, persistence: store.persistence)
        }
        store.save()
        let task = firstTask(AssistantSnapshot.build(household: store.household, refs: RefTable(), myName: me, now: now), "Twice")
        XCTAssertEqual(task?.recentGapsDays, [7, 7])
        XCTAssertEqual(task?.averageGapDays, 7)
    }

    // MARK: Refs

    func testRefsAreStableForTheConversation() {
        let store = TestStore()
        let bean = store.plant(nickname: "Bean", acquired: now)
        let mossy = store.plant(nickname: "Mossy", acquired: now)
        let refs = RefTable()
        _ = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        XCTAssertEqual(refs.ref(for: bean), "p1")
        XCTAssertEqual(refs.ref(for: mossy), "p2")
        XCTAssertEqual(refs.ref(for: bean.wateringTask!), "t1")

        // A new plant sorting first still gets the next number; the others keep theirs.
        let aloe = store.plant(nickname: "Aloe", acquired: now)
        let second = AssistantSnapshot.build(household: store.household, refs: refs, myName: me, now: now)
        XCTAssertEqual(second.plants.map(\.ref), ["p3", "p1", "p2"])
        XCTAssertEqual(refs.plant("p3", in: store.context), aloe)
        XCTAssertEqual(refs.task("t1", in: store.context), bean.wateringTask)

        // Unknown, wrong-kind and deleted refs resolve to nothing.
        XCTAssertNil(refs.plant("p99", in: store.context))
        XCTAssertNil(refs.plant("t1", in: store.context))
        XCTAssertNil(refs.project("j1", in: store.context))
        XCTAssertThrowsError(try refs.requireTask("t77", in: store.context)) { error in
            XCTAssertEqual(error as? ToolInputError, RefTable.unknown("t77", .task))
        }
        store.context.delete(mossy)
        store.save()
        XCTAssertNil(refs.plant("p2", in: store.context))
    }
}
