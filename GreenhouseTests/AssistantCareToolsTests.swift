import CoreData
import XCTest
@testable import Greenhouse

/// The care write tools (#54): what each proposes, how bad input is turned
/// away, the live re-check at Do it, and that applying goes through
/// CareSchedule. The last tests run a batch through the real session loop.
@MainActor
final class AssistantCareToolsTests: XCTestCase {
    private let now = day(2026, 12, 2, hour: 15)
    private let me = "Pat Fakename"
    private let partner = "Robin Testerly"
    private let calendar = Calendar.current

    private var store: TestStore!
    private var refs: RefTable!

    /// mark_done records its entry in CareUndoMemory (the simulator's standard
    /// defaults); put back whatever was there, even if a test fails midway.
    private var savedUndoEntries: Any?

    override func setUp() async throws {
        store = TestStore()
        refs = RefTable()
        savedUndoEntries = UserDefaults.standard.object(forKey: SettingsKey.careUndoEntries)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedUndoEntries, forKey: SettingsKey.careUndoEntries)
    }

    private var context: ToolContext {
        ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                    now: now, calendar: calendar, myName: me)
    }

    private func propose(_ handler: WriteToolHandler, _ input: JSONValue) throws -> [ProposedChange] {
        try handler.propose(input, refs, context).get()
    }

    private func error(_ handler: WriteToolHandler, _ input: JSONValue) -> ToolInputError? {
        if case .failure(let error) = handler.propose(input, refs, context) { return error }
        return nil
    }

    /// Precheck, then apply when it has no objection; the result line the session would send.
    @discardableResult
    private func run(_ change: ProposedChange) -> String {
        if let reason = change.precheck(context) { return "skipped: \(reason)" }
        let line = change.apply(context)
        store.save()
        return line
    }

    private func plant(_ name: String, acquired: Date? = nil) -> Plant {
        store.plant(nickname: name, acquired: acquired ?? day(2026, 11, 20))
    }

    private func reminder(_ name: String, every count: Int = 1, _ unit: IntervalUnit = .month,
                          for plants: [Plant], firstDue: Date? = nil) -> CareTask {
        let task = CareSchedule.makeTask(name: name, count: count, unit: unit, firstDue: firstDue ?? day(2026, 12, 5),
                                         plants: plants, household: store.household, context: store.context,
                                         persistence: store.persistence)
        store.save()
        return task
    }

    private func count(_ entity: String) -> Int {
        (try? store.context.count(for: NSFetchRequest<NSManagedObject>(entityName: entity))) ?? -1
    }

    func testHandlersCoverTheFiveCareTools() {
        XCTAssertEqual(CareTools.handlers.map(\.name), ["mark_done", "snooze", "change_interval", "add_task", "delete_task"])
    }

    // MARK: mark_done

    func testMarkDoneProposesOneRowPerTaskAndLogsThroughCareSchedule() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let feed = reminder("Fertilize", for: [beta])
        let water = refs.ref(for: alpha.wateringTask!), fert = refs.ref(for: feed)

        let rows = try propose(CareTools.markDone, ["task_refs": [.string(water), .string(fert), .string(water)]])
        XCTAssertEqual(rows.map(\.title), ["Water Alpha: mark done", "Fertilize for Beta: mark done"], "one row each, duplicates dropped")
        XCTAssertEqual(rows[0].detail, "Next due " + Lineage.format(day(2026, 12, 9, hour: 0)))
        XCTAssertFalse(rows.contains(where: \.destructive))
        XCTAssertEqual(rows.map(\.kind), [.done, .done])
        XCTAssertNil(rows[0].warning)
        XCTAssertEqual(count("CareLog"), 0, "proposing changes nothing")

        // A snooze is cleared by marking done, the same as a Done tap.
        CareSchedule.snooze(alpha.wateringTask!, days: 3, now: now, calendar: calendar)
        let line = run(rows[0])
        XCTAssertEqual(line, "applied: done; next due 2026-12-09.")
        let log = try XCTUnwrap(alpha.wateringTask?.lastLog)
        XCTAssertEqual(log.doneBy, me)
        XCTAssertEqual(log.doneAt, now)
        XCTAssertNil(alpha.wateringTask?.snoozedUntil)
        XCTAssertEqual(CareSchedule.nextDue(for: alpha.wateringTask!), day(2026, 12, 9, hour: 0))
        // Hold-to-undo on the Care row knows this entry, as after a Done tap.
        XCTAssertEqual(CareUndoMemory.shared.undoableLog(for: alpha.wateringTask!, now: now), log)

        XCTAssertEqual(run(rows[1]), "applied: done; next due 2027-01-02.")
        XCTAssertEqual(feed.logs?.count, 1)
    }

    func testMarkDoneOnAOneTimeTaskFinishesIt() throws {
        let alpha = plant("Alpha")
        let repot = reminder("Repot", every: 0, .once, for: [alpha], firstDue: day(2026, 12, 2))
        let rows = try propose(CareTools.markDone, ["task_refs": [.string(refs.ref(for: repot))]])
        XCTAssertEqual(rows.first?.detail, "One-time, so this finishes it")
        XCTAssertEqual(run(rows[0]), "applied: done, and finished (one-time).")
        XCTAssertTrue(repot.isArchived)
    }

    func testMarkDoneSkipsATaskTheOtherPhoneDidToday() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let rows = try propose(CareTools.markDone, ["task_refs": [.string(refs.ref(for: alpha.wateringTask!)),
                                                                  .string(refs.ref(for: beta.wateringTask!))]])
        XCTAssertNil(rows[0].precheck(context))

        // Synced in from the other phone after the card went up.
        CareSchedule.markDone(alpha.wateringTask!, by: partner, at: day(2026, 12, 2, hour: 9), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()

        XCTAssertEqual(rows[0].precheck(context), "already done today by partner")
        XCTAssertEqual(run(rows[0]), "skipped: already done today by partner")
        XCTAssertEqual(alpha.wateringTask?.logs?.count, 1, "not logged twice")
        XCTAssertEqual(run(rows[1]), "applied: done; next due 2026-12-09.")

        // Done yesterday doesn't count.
        let gamma = plant("Gamma")
        CareSchedule.markDone(gamma.wateringTask!, by: partner, at: day(2026, 12, 1, hour: 22), household: store.household,
                              context: store.context, persistence: store.persistence)
        let gammaRows = try propose(CareTools.markDone, ["task_refs": [.string(refs.ref(for: gamma.wateringTask!))]])
        XCTAssertNil(gammaRows[0].precheck(context))
    }

    func testMarkDoneWarnsWhenAlreadyDoneTodayAtProposeTime() throws {
        let alpha = plant("Alpha")
        CareSchedule.markDone(alpha.wateringTask!, by: me, at: day(2026, 12, 2, hour: 8), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()
        let rows = try propose(CareTools.markDone, ["task_refs": [.string(refs.ref(for: alpha.wateringTask!))]])
        XCTAssertEqual(rows[0].warning, "Already done today by you, so it'll be skipped.")
        XCTAssertEqual(rows[0].precheck(context), "already done today by you")
    }

    func testMarkDoneRejectsBadInput() {
        let alpha = plant("Alpha")
        let water = refs.ref(for: alpha.wateringTask!)
        XCTAssertNotNil(error(CareTools.markDone, [:]))
        XCTAssertNotNil(error(CareTools.markDone, ["task_refs": []]))
        XCTAssertNotNil(error(CareTools.markDone, ["task_refs": .string(water)]))
        XCTAssertTrue(error(CareTools.markDone, ["task_refs": [.string(water), "t99"]])?.message.contains("t99") == true)
        XCTAssertNotNil(error(CareTools.markDone, ["task_refs": [.string(refs.ref(for: alpha))]]), "a plant ref isn't a task ref")
        XCTAssertEqual(count("CareLog"), 0)
    }

    // MARK: snooze

    func testSnoozeProposesAndAppliesThroughCareSchedule() throws {
        let alpha = plant("Alpha")
        let feed = reminder("Fertilize", for: [alpha], firstDue: day(2026, 12, 5))
        let rows = try propose(CareTools.snooze, ["task_refs": [.string(refs.ref(for: feed))], "days": 3])
        XCTAssertEqual(rows.map(\.title), ["Fertilize for Alpha: snooze 3 days"])
        let preview = CareSchedule.snoozedDate(for: feed, days: 3, now: now, calendar: calendar)
        XCTAssertEqual(rows[0].detail, "Next due " + Lineage.format(preview))
        XCTAssertEqual(rows[0].kind, .snooze)
        XCTAssertNil(feed.snoozedUntil, "proposing changes nothing")

        XCTAssertEqual(run(rows[0]), "applied: snoozed; next due 2026-12-08.")
        XCTAssertEqual(feed.snoozedUntil, preview)

        // One day reads "1 day".
        let one = try propose(CareTools.snooze, ["task_refs": [.string(refs.ref(for: alpha.wateringTask!))], "days": 1.0])
        XCTAssertEqual(one.first?.title, "Water Alpha: snooze 1 day")
    }

    func testSnoozeOfAnOverdueTaskCountsFromToday() throws {
        let alpha = plant("Alpha", acquired: day(2026, 11, 1))  // watering due Nov 8: overdue
        let rows = try propose(CareTools.snooze, ["task_refs": [.string(refs.ref(for: alpha.wateringTask!))], "days": 2])
        XCTAssertEqual(rows[0].detail, "Next due " + Lineage.format(day(2026, 12, 4, hour: 0)))
        run(rows[0])
        XCTAssertEqual(alpha.wateringTask?.snoozedUntil, day(2026, 12, 4, hour: 0))
    }

    func testSnoozeValidatesDays() {
        let alpha = plant("Alpha")
        let task: JSONValue = [.string(refs.ref(for: alpha.wateringTask!))]
        for bad: JSONValue in [0, 31, -2, 2.5, "3", .null] {
            let message = error(CareTools.snooze, ["task_refs": task, "days": bad])?.message
            XCTAssertEqual(message, "days must be a whole number from 1 to 30.", "\(bad)")
        }
        XCTAssertNotNil(error(CareTools.snooze, ["task_refs": task]))
        XCTAssertNotNil(error(CareTools.snooze, ["task_refs": ["t42"], "days": 2]))
        XCTAssertNil(alpha.wateringTask?.snoozedUntil)
    }

    // MARK: change_interval

    func testChangeIntervalSavesLikeTheEditSheet() throws {
        let alpha = plant("Alpha")
        let water = try XCTUnwrap(alpha.wateringTask)
        CareSchedule.markDone(water, by: me, at: day(2026, 11, 27), household: store.household,
                              context: store.context, persistence: store.persistence)
        // A "keep the original timing" date from an earlier snooze.
        water.dueOverride = day(2026, 12, 20)
        store.save()

        let rows = try propose(CareTools.changeInterval, ["task_ref": .string(refs.ref(for: water)), "count": 2, "unit": "week"])
        XCTAssertEqual(rows.map(\.title), ["Water Alpha: every 2 weeks"])
        XCTAssertEqual(rows[0].detail, "Was every 7 days")
        XCTAssertEqual(rows[0].kind, .interval)
        XCTAssertEqual(water.intervalCount, 7, "proposing changes nothing")
        XCTAssertEqual(water.dueOverride, day(2026, 12, 20))

        XCTAssertEqual(run(rows[0]), "applied: now every 2 weeks; next due 2026-12-11.")
        XCTAssertEqual(water.intervalCount, 2)
        XCTAssertEqual(water.unit, .week)
        XCTAssertNil(water.dueOverride, "a new schedule replaces the leftover date")
    }

    func testChangeIntervalToTheSameProposesNothingAndRechecks() throws {
        let alpha = plant("Alpha")
        let water = refs.ref(for: alpha.wateringTask!)
        XCTAssertEqual(try propose(CareTools.changeInterval, ["task_ref": .string(water), "count": 7, "unit": "day"]).count, 0)

        let rows = try propose(CareTools.changeInterval, ["task_ref": .string(water), "count": 1, "unit": "month"])
        XCTAssertEqual(rows[0].title, "Water Alpha: monthly")
        // The other phone made the same change first.
        CareSchedule.setInterval(alpha.wateringTask!, count: 1, unit: .month)
        XCTAssertEqual(rows[0].precheck(context), "it's already monthly")
    }

    func testChangeIntervalValidatesCountAndUnit() {
        let alpha = plant("Alpha")
        let water: JSONValue = .string(refs.ref(for: alpha.wateringTask!))
        for bad: JSONValue in [0, 366, 1.5] {
            XCTAssertEqual(error(CareTools.changeInterval, ["task_ref": water, "count": bad, "unit": "day"])?.message,
                           "count must be a whole number from 1 to 365.")
        }
        for bad: JSONValue in ["once", "year", "days", .null] {
            XCTAssertEqual(error(CareTools.changeInterval, ["task_ref": water, "count": 3, "unit": bad])?.message,
                           "unit must be day, week or month.")
        }
        XCTAssertNotNil(error(CareTools.changeInterval, ["task_ref": "t9", "count": 3, "unit": "day"]))
        XCTAssertEqual(alpha.wateringTask?.intervalCount, 7)
    }

    // MARK: add_task

    func testAddTaskMakesAReminderThroughCareSchedule() throws {
        let alpha = plant("Alpha")
        let rows = try propose(CareTools.addTask, ["plant_ref": .string(refs.ref(for: alpha)), "name": "  Mist leaves ",
                                                    "count": 3, "unit": "day", "is_watering": false])
        XCTAssertEqual(rows.map(\.title), ["Alpha: add “Mist leaves”, every 3 days"])
        XCTAssertEqual(rows[0].detail, "First due today")
        XCTAssertEqual(rows[0].kind, .add)
        XCTAssertNil(rows[0].warning)
        XCTAssertEqual(count("CareTask"), 1, "proposing changes nothing")

        let line = run(rows[0])
        let task = try XCTUnwrap(alpha.activeTasks.first { $0.name == "Mist leaves" })
        XCTAssertEqual(line, "applied: added as \(refs.ref(for: task)); first due 2026-12-02.")
        XCTAssertEqual(task.intervalCount, 3)
        XCTAssertEqual(task.unit, .day)
        XCTAssertFalse(task.isWatering)
        XCTAssertNotNil(task.uuid)
        XCTAssertEqual(task.household, store.household)
        XCTAssertEqual(task.plants, [alpha])
        XCTAssertEqual(task.firstDue, day(2026, 12, 2, hour: 0))
        XCTAssertEqual(CareSchedule.status(of: task, now: now), .today)
    }

    func testAddTaskWarnsAboutADuplicateName() throws {
        let alpha = plant("Alpha")
        _ = reminder("Fertilize", for: [alpha])
        let rows = try propose(CareTools.addTask, ["plant_ref": .string(refs.ref(for: alpha)), "name": "fertilize",
                                                    "count": 2, "unit": "week", "is_watering": false])
        XCTAssertEqual(rows[0].warning, "Alpha already has “Fertilize”, monthly.")
    }

    func testAddTaskWateringOnlyWhenThePlantHasNone() throws {
        let alpha = plant("Alpha")
        let message = error(CareTools.addTask, ["plant_ref": .string(refs.ref(for: alpha)), "name": "Water",
                                                "count": 5, "unit": "day", "is_watering": true])?.message
        XCTAssertTrue(message?.contains("already has a watering reminder") == true)
        XCTAssertTrue(message?.contains(refs.ref(for: alpha.wateringTask!)) == true)

        // A plant whose watering reminder was retired can get a new one, named for its medium.
        let beta = plant("Beta")
        beta.mediumValue = .water
        beta.wateringTask?.isArchived = true
        store.save()
        let rows = try propose(CareTools.addTask, ["plant_ref": .string(refs.ref(for: beta)), "name": "Hydrate",
                                                    "count": 2, "unit": "week", "is_watering": true])
        XCTAssertEqual(rows[0].title, "Beta: add watering, every 2 weeks")
        run(rows[0])
        XCTAssertEqual(beta.wateringTask?.isWatering, true)
        XCTAssertEqual(beta.wateringTask?.name, GrowMedium.water.careTaskName)
        XCTAssertEqual(beta.wateringTask?.intervalCount, 2)
    }

    func testAddTaskValidatesInput() {
        let alpha = plant("Alpha")
        let ref: JSONValue = .string(refs.ref(for: alpha))
        let good: [String: JSONValue] = ["plant_ref": ref, "name": "Rotate", "count": 1, "unit": "week", "is_watering": false]
        func with(_ key: String, _ value: JSONValue?) -> JSONValue {
            var input = good
            input[key] = value
            return .object(input)
        }
        XCTAssertNotNil(error(CareTools.addTask, with("plant_ref", "p77")))
        XCTAssertNotNil(error(CareTools.addTask, with("plant_ref", nil)))
        XCTAssertNotNil(error(CareTools.addTask, with("name", "   ")))
        XCTAssertNotNil(error(CareTools.addTask, with("name", .string(String(repeating: "x", count: 81)))))
        XCTAssertNotNil(error(CareTools.addTask, with("count", 0)))
        XCTAssertNotNil(error(CareTools.addTask, with("count", 400)))
        XCTAssertNotNil(error(CareTools.addTask, with("unit", "once")))
        XCTAssertNotNil(error(CareTools.addTask, with("is_watering", "no")))
        XCTAssertNotNil(error(CareTools.addTask, with("is_watering", nil)))
        alpha.statusValue = .stapled
        XCTAssertNotNil(error(CareTools.addTask, .object(good)), "not for a plant that's off the list")
        XCTAssertEqual(count("CareTask"), 1)
    }

    // MARK: delete_task

    func testDeleteRowIsRedAndNamesReminderAndPlant() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let feed = reminder("Fertilize", for: [alpha, beta])
        CareSchedule.markDone(feed, by: me, at: day(2026, 11, 25), household: store.household,
                              context: store.context, persistence: store.persistence)
        let lights = reminder("Clean grow lights", for: [])

        let rows = try propose(CareTools.deleteTask, ["task_ref": .string(refs.ref(for: feed))])
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].destructive)
        XCTAssertEqual(rows[0].kind, .delete)
        XCTAssertEqual(rows[0].title, "Delete “Fertilize” for Alpha, Beta")
        XCTAssertEqual(rows[0].detail, "Its 1 care entry goes with it")

        let household = try propose(CareTools.deleteTask, ["task_ref": .string(refs.ref(for: lights))])
        XCTAssertEqual(household[0].title, "Delete “Clean grow lights” (whole household)")
        XCTAssertEqual(household[0].detail, "No care history yet")

        XCTAssertEqual(run(rows[0]), "applied: deleted.")
        XCTAssertTrue(feed.isDeleted || feed.managedObjectContext == nil)
        XCTAssertEqual(count("CareLog"), 0, "its history goes with it")
        XCTAssertEqual(alpha.activeTasks.map(\.name), ["Water"])
        XCTAssertNotNil(refs.task(refs.ref(for: lights), in: store.context), "the other stays")
    }

    /// The other phone deletes or retires things after the card went up: every
    /// row re-resolves its ref at Do it and skips, touching nothing.
    func testRowsSkipWhenTheirObjectIsRemovedBeforeDoIt() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let feed = reminder("Fertilize", for: [alpha])
        let prune = reminder("Prune", for: [alpha])
        let feedRef: JSONValue = .string(refs.ref(for: feed)), pruneRef: JSONValue = .string(refs.ref(for: prune))
        let rows = try [
            propose(CareTools.markDone, ["task_refs": [feedRef]]),
            propose(CareTools.snooze, ["task_refs": [feedRef], "days": 2]),
            propose(CareTools.changeInterval, ["task_ref": feedRef, "count": 2, "unit": "week"]),
            propose(CareTools.markDone, ["task_refs": [pruneRef]]),
            propose(CareTools.addTask, ["plant_ref": .string(refs.ref(for: beta)), "name": "Mist",
                                        "count": 2, "unit": "day", "is_watering": false]),
        ].flatMap { $0 }
        XCTAssertEqual(rows.count, 5)

        store.context.delete(feed)
        prune.isArchived = true
        beta.statusValue = .stapled
        store.save()

        let reasons = rows.map { $0.precheck(context) }
        XCTAssertEqual(reasons, ["that reminder is gone or finished", "that reminder is gone or finished",
                                 "that reminder is gone or finished", "that reminder is gone or finished",
                                 "that plant is gone"])
        // apply on its own (no precheck) also only touches a live object.
        XCTAssertEqual(rows.map { $0.apply(context) }, Array(repeating: "skipped: that reminder is gone or finished", count: 4)
            + ["skipped: that plant is gone"])
        XCTAssertEqual(count("CareLog"), 0)
        XCTAssertNil(prune.snoozedUntil)
        XCTAssertEqual(beta.activeTasks.count, 1)
    }

    /// A reminder whose plants were all combined or split away leaves the Care
    /// tab and notifications; the assistant treats it the same way.
    func testTaskLeftBehindByItsPlantsIsSkippedAndTurnedAway() throws {
        let alpha = plant("Alpha")
        let feed = reminder("Fertilize", for: [alpha])
        let ref: JSONValue = .string(refs.ref(for: feed))
        let rows = try [
            propose(CareTools.deleteTask, ["task_ref": ref]),
            propose(CareTools.markDone, ["task_refs": [ref]]),
            propose(CareTools.snooze, ["task_refs": [ref], "days": 2]),
            propose(CareTools.changeInterval, ["task_ref": ref, "count": 3, "unit": "week"]),
        ].flatMap { $0 }
        XCTAssertEqual(rows.first?.title, "Delete “Fertilize” for Alpha")

        alpha.statusValue = .stapled
        store.save()

        XCTAssertEqual(rows.map { $0.precheck(context) }, ["it's already gone"]
            + Array(repeating: "that reminder is gone or finished", count: 3))
        XCTAssertFalse(feed.isDeleted)
        XCTAssertEqual(feed.logs?.count ?? 0, 0)
        XCTAssertNil(feed.snoozedUntil)
        XCTAssertEqual(feed.intervalCount, 1)
        // Proposed now, it's an error, never a "(whole household)" row.
        XCTAssertNotNil(error(CareTools.deleteTask, ["task_ref": ref]))
        XCTAssertNotNil(error(CareTools.markDone, ["task_refs": [ref]]))
    }

    func testSnoozeSkipsWhenTheDueDateMovedBeforeDoIt() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let rows = try propose(CareTools.snooze, ["task_refs": [.string(refs.ref(for: alpha.wateringTask!)),
                                                                .string(refs.ref(for: beta.wateringTask!))], "days": 3])
        XCTAssertNil(rows[0].precheck(context))

        // The other phone snoozes Alpha and waters Beta after the card went up.
        CareSchedule.snooze(alpha.wateringTask!, days: 2, now: now, calendar: calendar)
        CareSchedule.markDone(beta.wateringTask!, by: partner, at: day(2026, 12, 2, hour: 10), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()
        let alphaDue = alpha.wateringTask?.snoozedUntil

        XCTAssertEqual(rows.map { $0.precheck(context) }, ["its due date changed since", "its due date changed since"])
        XCTAssertEqual(alpha.wateringTask?.snoozedUntil, alphaDue, "not snoozed on top")
        XCTAssertNil(beta.wateringTask?.snoozedUntil)
    }

    func testAddTaskSkipsADuplicateThatAppearedButNotOneTheUserSawFlagged() throws {
        let alpha = plant("Alpha"), beta = plant("Beta")
        let ref: JSONValue = .string(refs.ref(for: alpha))
        // Two calls in one batch both add "Mist" to Alpha: neither was flagged at propose.
        let first = try propose(CareTools.addTask, ["plant_ref": ref, "name": "Mist", "count": 2, "unit": "day", "is_watering": false])
        let second = try propose(CareTools.addTask, ["plant_ref": ref, "name": "mist", "count": 3, "unit": "day", "is_watering": false])
        XCTAssertNil(first[0].warning)
        XCTAssertNil(second[0].warning)
        XCTAssertTrue(run(first[0]).hasPrefix("applied: added as "))
        XCTAssertEqual(run(second[0]), "skipped: a reminder with that name already exists")
        XCTAssertEqual(alpha.activeTasks.filter { $0.name?.lowercased() == "mist" }.count, 1)

        // Flagged on the card and confirmed anyway: it goes through.
        _ = reminder("Rotate", every: 1, .week, for: [beta])
        let flagged = try propose(CareTools.addTask, ["plant_ref": .string(refs.ref(for: beta)), "name": "Rotate",
                                                       "count": 2, "unit": "week", "is_watering": false])
        XCTAssertNotNil(flagged[0].warning)
        XCTAssertTrue(run(flagged[0]).hasPrefix("applied: added as "))
        XCTAssertEqual(beta.activeTasks.filter { $0.name == "Rotate" }.count, 2)
    }

    func testDeleteRejectsWateringAndRechecksWhenGone() throws {
        let alpha = plant("Alpha")
        XCTAssertEqual(error(CareTools.deleteTask, ["task_ref": .string(refs.ref(for: alpha.wateringTask!))])?.message,
                       "Watering reminders can't be deleted. Use change_interval or snooze instead.")
        XCTAssertNotNil(error(CareTools.deleteTask, ["task_ref": "t50"]))

        let feed = reminder("Fertilize", for: [alpha])
        let rows = try propose(CareTools.deleteTask, ["task_ref": .string(refs.ref(for: feed))])
        // Deleted on the other phone before Do it.
        store.context.delete(feed)
        store.save()
        XCTAssertEqual(rows[0].precheck(context), "it's already gone")
        XCTAssertEqual(alpha.activeTasks.count, 1)
    }

    func testArchivedTasksAreTurnedAway() {
        let alpha = plant("Alpha")
        let retired = reminder("Prune", for: [alpha])
        retired.isArchived = true
        store.save()
        let ref: JSONValue = .string(refs.ref(for: retired))
        XCTAssertNotNil(error(CareTools.markDone, ["task_refs": [ref]]))
        XCTAssertNotNil(error(CareTools.snooze, ["task_refs": [ref], "days": 2]))
        XCTAssertNotNil(error(CareTools.changeInterval, ["task_ref": ref, "count": 2, "unit": "week"]))
        XCTAssertNotNil(error(CareTools.deleteTask, ["task_ref": ref]))
    }

    // MARK: Through the session: one card for the batch

    func testThreeChangesInOneTurnMakeOneCardAndApplyAll() async throws {
        let transport = FakeTransport()
        let defaults = UserDefaults(suiteName: "AssistantCareToolsTests.\(UUID().uuidString)")!
        defaults.set(me, forKey: SettingsKey.myName)
        var reschedules = 0
        let session = AssistantSession(
            config: AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: "test-token"),
            transport: transport, persistence: store.persistence, defaults: defaults,
            reschedule: { reschedules += 1 }, now: { [now] in now }
        )
        let alpha = plant("Alpha"), beta = plant("Beta"), gamma = plant("Gamma")
        let feed = reminder("Fertilize", for: [gamma])
        transport.responses = [
            FakeTransport.reply([
                ["type": "text", "text": "Here's the plan."],
                toolUse("tu1", "mark_done", ["task_refs": ["t1", "t2"]]),
                toolUse("tu2", "delete_task", ["task_ref": "t4"]),
            ], stop: "tool_use"),
        ]
        session.draft = "Watered Alpha and Beta, and drop Gamma's fertilizer"
        await session.send()

        // The refs the model used are the ones the snapshot gave out.
        let plants = transport.bodies[0]["snapshot"]?["plants"]?.array ?? []
        let tasksByName = Dictionary(uniqueKeysWithValues: plants.flatMap { plant in
            (plant["tasks"]?.array ?? []).map { ("\(plant["name"]?.string ?? "")/\($0["name"]?.string ?? "")", $0["ref"]?.string ?? "") }
        })
        XCTAssertEqual(tasksByName["Alpha/Water"], "t1")
        XCTAssertEqual(tasksByName["Beta/Water"], "t2")
        XCTAssertEqual(tasksByName["Gamma/Fertilize"], "t4")

        let cardID = try XCTUnwrap(session.pendingCardID)
        guard case .card(let card) = session.entries.last?.kind else { return XCTFail("no card") }
        XCTAssertEqual(card.rows.map(\.title), ["Water Alpha: mark done", "Water Beta: mark done", "Delete “Fertilize” for Gamma"])
        XCTAssertEqual(card.rows.map(\.destructive), [false, false, true])
        XCTAssertEqual(card.confirmTitle, "Apply all")
        XCTAssertEqual(count("CareLog"), 0)

        // Beta gets watered on the other phone before Apply all.
        CareSchedule.markDone(beta.wateringTask!, by: partner, at: day(2026, 12, 2, hour: 11), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()

        transport.responses = [FakeTransport.text("Done. Beta was already watered.")]
        await session.confirm()

        XCTAssertEqual(reschedules, 1)
        XCTAssertFalse(store.context.hasChanges, "saved")
        XCTAssertEqual(alpha.wateringTask?.lastLog?.doneBy, me)
        XCTAssertEqual(beta.wateringTask?.logs?.count, 1)
        XCTAssertTrue(feed.isDeleted || feed.managedObjectContext == nil)
        XCTAssertEqual(gamma.activeTasks.map(\.name), ["Water"])

        var results: [String: String] = [:]
        for block in transport.messages(1).last?["content"]?.array ?? [] where block["type"] == "tool_result" {
            results[block["tool_use_id"]?.string ?? ""] = block["content"]?.string
        }
        XCTAssertEqual(results["tu1"], "Water Alpha: mark done: applied: done; next due 2026-12-09.\n"
            + "Water Beta: mark done: skipped: already done today by partner")
        XCTAssertEqual(results["tu2"], "applied: deleted.")
        guard case .card(let done) = session.entries.first(where: { $0.id == cardID })?.kind else { return XCTFail("card gone") }
        XCTAssertEqual(done.outcome, .applied(count: 2, skipped: ["Water Beta: mark done: already done today by partner"]))
    }

    func testCancelLeavesEverythingAsItWas() async throws {
        let transport = FakeTransport()
        let defaults = UserDefaults(suiteName: "AssistantCareToolsTests.\(UUID().uuidString)")!
        var reschedules = 0
        let session = AssistantSession(
            config: AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: "test-token"),
            transport: transport, persistence: store.persistence, defaults: defaults,
            reschedule: { reschedules += 1 }, now: { [now] in now }
        )
        let alpha = plant("Alpha")
        transport.responses = [
            FakeTransport.reply([
                toolUse("tu1", "snooze", ["task_refs": ["t1"], "days": 4]),
                toolUse("tu2", "change_interval", ["task_ref": "t1", "count": 10, "unit": "day"]),
            ], stop: "tool_use"),
            FakeTransport.text("Okay, left it alone."),
        ]
        session.draft = "Push Alpha's watering"
        await session.send()
        XCTAssertNotNil(session.pendingCardID)
        await session.cancel()

        XCTAssertEqual(reschedules, 0)
        XCTAssertNil(alpha.wateringTask?.snoozedUntil)
        XCTAssertEqual(alpha.wateringTask?.intervalCount, 7)
        let contents = (transport.messages(1).last?["content"]?.array ?? []).compactMap { $0["content"]?.string }
        XCTAssertEqual(contents, ["User declined.", "User declined."])
    }
}
