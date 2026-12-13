import CoreData

/// The assistant's care write tools: `mark_done`, `snooze`, `change_interval`,
/// `add_task`, `delete_task`. Each proposes rows for the confirm card and
/// applies them through CareSchedule, the same code the Care tab uses.
///
/// Rows keep the ref, not the object: precheck and apply look the task up
/// again when the user taps Do it, so a reminder deleted or finished on the
/// other phone in the meantime is skipped instead of touched.
enum CareTools {
    static let handlers: [WriteToolHandler] = [markDone, snooze, changeInterval, addTask, deleteTask]

    /// Longest reminder name `add_task` takes.
    static let maxNameLength = 80

    // MARK: - mark_done

    /// `mark_done { task_refs }`: one row per reminder, logged under this
    /// phone's name. Skipped at Do it if someone already did it today.
    static let markDone = WriteToolHandler(name: "mark_done", proposing: { input, refs, context in
        try uniqueTaskRefs(input).map { ref in
            let task = try activeTask(ref, refs, context)
            let detail: String = task.unit == .once
                ? "One-time, so this finishes it"
                : "Next due " + Lineage.format(CareSchedule.addInterval(
                    Int(task.intervalCount), task.unit, to: context.calendar.startOfDay(for: context.now),
                    calendar: context.calendar))
            return ProposedChange(
                title: "\(label(task)): mark done",
                detail: detail,
                kind: .done,
                warning: doneToday(task, context).map { "Already \($0), so it'll be skipped." },
                precheck: { live in
                    guard let task = liveTask(ref, refs, live) else { return gone }
                    return doneToday(task, live).map { "already \($0)" }
                },
                apply: { live in
                    guard let task = liveTask(ref, refs, live) else { return "skipped: \(gone)" }
                    let log = CareSchedule.markDone(task, by: live.myName, at: live.now, household: live.household,
                                                    context: live.context, persistence: live.persistence)
                    // Like a Done tap or Siri: the Care row can take it back with hold-to-undo.
                    MainActor.assumeIsolated {
                        CareUndoMemory.shared.remember(log, now: live.now, calendar: live.calendar)
                    }
                    if task.unit == .once { return "applied: done, and finished (one-time)." }
                    return "applied: done; next due \(nextDueString(task, live))."
                }
            )
        }
    })

    // MARK: - snooze

    /// `snooze { task_refs, days }`: pushes each reminder out `days` days from
    /// its due date, or from today if it's overdue (CareSchedule.snooze).
    static let snooze = WriteToolHandler(name: "snooze", proposing: { input, refs, context in
        let refList = try uniqueTaskRefs(input)
        let days = try input.requiredInt("days", in: 1...30)
        return try refList.map { ref in
            let task = try activeTask(ref, refs, context)
            // The due date the user saw; if it moves before Do it (the other
            // phone snoozed it or marked it done), "3 more days" means something else.
            let dueWhenProposed = CareSchedule.nextDue(for: task, calendar: context.calendar)
            return ProposedChange(
                title: "\(label(task)): snooze \(days) \(IntervalUnit.day.label(count: days))",
                detail: "Next due " + Lineage.format(snoozedDue(task, days: days, context)),
                kind: .snooze,
                precheck: { live in
                    guard let task = liveTask(ref, refs, live) else { return gone }
                    return CareSchedule.nextDue(for: task, calendar: live.calendar) == dueWhenProposed
                        ? nil : "its due date changed since"
                },
                apply: { live in
                    guard let task = liveTask(ref, refs, live) else { return "skipped: \(gone)" }
                    CareSchedule.snooze(task, days: days, now: live.now, calendar: live.calendar)
                    return "applied: snoozed; next due \(nextDueString(task, live))."
                }
            )
        }
    })

    // MARK: - change_interval

    /// `change_interval { task_ref, count, unit }`: a new repeat, saved the way
    /// the Edit reminder sheet saves one. Proposes nothing if it's already that.
    static let changeInterval = WriteToolHandler(name: "change_interval", proposing: { input, refs, context in
        let ref = try input.requiredString("task_ref")
        let count = try input.requiredInt("count", in: 1...365)
        let unit = try input.requiredUnit()
        let task = try activeTask(ref, refs, context)
        guard !hasInterval(task, count, unit) else { return [] }
        let new = CareSchedule.cadence(count: count, unit: unit)
        return [ProposedChange(
            title: "\(label(task)): \(new)",
            detail: "Was \(CareSchedule.cadence(count: Int(task.intervalCount), unit: task.unit))",
            kind: .interval,
            precheck: { live in
                guard let task = liveTask(ref, refs, live) else { return gone }
                return hasInterval(task, count, unit) ? "it's already \(new)" : nil
            },
            apply: { live in
                guard let task = liveTask(ref, refs, live) else { return "skipped: \(gone)" }
                setInterval(task, count: count, unit: unit)
                return "applied: now \(new); next due \(nextDueString(task, live))."
            }
        )]
    })

    /// What the Edit reminder sheet does on Save when the repeat changes
    /// (CareView's `save`): a new schedule replaces a date left over from a
    /// one-off snooze.
    static func setInterval(_ task: CareTask, count: Int, unit: IntervalUnit) {
        if Int(task.intervalCount) != count || task.unit != unit { task.dueOverride = nil }
        task.intervalCount = Int64(count)
        task.unit = unit
    }

    // MARK: - add_task

    /// `add_task { plant_ref, name, count, unit, is_watering }`: a new
    /// reminder for one plant, first due today (the New reminder sheet's
    /// default). A watering reminder is named for the plant's medium, like the
    /// one a new plant gets, and a plant only ever has one.
    static let addTask = WriteToolHandler(name: "add_task", proposing: { input, refs, context in
        let plantRef = try input.requiredString("plant_ref")
        let rawName = try input.requiredString("name")
        let count = try input.requiredInt("count", in: 1...365)
        let unit = try input.requiredUnit()
        let isWatering = try input.requiredBool("is_watering")
        guard rawName.count <= maxNameLength else {
            throw ToolInputError("name must be at most \(maxNameLength) characters.")
        }
        let plant = try refs.requirePlant(plantRef, in: context.context)
        guard plant.isActive else {
            throw ToolInputError("\(plantRef) isn't on the plant list any more, so it can't get reminders.")
        }
        if isWatering, let watering = plant.wateringTask {
            throw ToolInputError("\(plantRef) already has a watering reminder (\(refs.ref(for: watering))). "
                + "Use change_interval to change how often.")
        }
        let name = isWatering ? plant.mediumValue.careTaskName : rawName
        let cadence = CareSchedule.cadence(count: count, unit: unit)
        let duplicate = isWatering ? nil : sameName(name, on: plant)
        return [ProposedChange(
            title: "\(plant.displayName): add \(isWatering ? "watering" : "“\(name)”"), \(cadence)",
            detail: "First due today",
            kind: .add,
            warning: duplicate.map {
                "\(plant.displayName) already has “\($0.name ?? name)”, "
                    + CareSchedule.cadence(count: Int($0.intervalCount), unit: $0.unit) + "."
            },
            precheck: { live in
                guard let plant = refs.plant(plantRef, in: live.context), plant.isActive else {
                    return "that plant is gone"
                }
                if isWatering { return plant.wateringTask != nil ? "it already has a watering reminder" : nil }
                // A duplicate flagged on the card was confirmed knowingly; one that
                // appeared since (an earlier row, the other phone) wasn't.
                return duplicate == nil && sameName(name, on: plant) != nil
                    ? "a reminder with that name already exists" : nil
            },
            apply: { live in
                guard let plant = refs.plant(plantRef, in: live.context), plant.isActive else {
                    return "skipped: that plant is gone"
                }
                let firstDue = live.calendar.startOfDay(for: live.now)
                let task = CareSchedule.makeTask(name: name, count: count, unit: unit, firstDue: firstDue,
                                                 isWatering: isWatering, plants: [plant], household: live.household,
                                                 context: live.context, persistence: live.persistence)
                let due = AssistantSnapshot.dayString(firstDue, calendar: live.calendar)
                return "applied: added as \(refs.ref(for: task)); first due \(due)."
            }
        )]
    })

    // MARK: - delete_task

    /// `delete_task { task_ref }`: deletes the reminder and its history, as
    /// Delete reminder in the Edit sheet does. Watering can't be deleted there,
    /// so it can't be here either.
    static let deleteTask = WriteToolHandler(name: "delete_task", proposing: { input, refs, context in
        let ref = try input.requiredString("task_ref")
        let task = try activeTask(ref, refs, context)
        guard !task.isWatering else {
            throw ToolInputError("Watering reminders can't be deleted. Use change_interval or snooze instead.")
        }
        let entries = (task.logs ?? []).count
        return [ProposedChange(
            title: "Delete “\(reminderName(task))” \(plantsPhrase(task))",
            detail: entries == 0 ? "No care history yet"
                : "Its \(entries) care \(entries == 1 ? "entry goes" : "entries go") with it",
            destructive: true,
            kind: .delete,
            precheck: { live in liveTask(ref, refs, live) == nil ? "it's already gone" : nil },
            apply: { live in
                guard let task = liveTask(ref, refs, live) else { return "skipped: it's already gone" }
                live.context.delete(task)
                return "applied: deleted."
            }
        )]
    })

    // MARK: - Helpers

    private static let gone = "that reminder is gone or finished"

    /// `task_refs`, in order, each once.
    private static func uniqueTaskRefs(_ input: JSONValue) throws -> [String] {
        var seen = Set<String>()
        return try input.requiredStringArray("task_refs").filter { seen.insert($0).inserted }
    }

    /// The live task for `ref` while it's on the Care list, or an error the
    /// model can act on.
    private static func activeTask(_ ref: String, _ refs: RefTable, _ context: ToolContext) throws -> CareTask {
        let task = try refs.requireTask(ref, in: context.context)
        guard onCareList(task) else {
            throw ToolInputError("\(ref) is finished or retired; it's not on the Care list any more.")
        }
        return task
    }

    /// The task again at Do it time; nil once it's deleted, archived, or all
    /// its plants have left the list.
    private static func liveTask(_ ref: String, _ refs: RefTable, _ context: ToolContext) -> CareTask? {
        guard let task = refs.task(ref, in: context.context), onCareList(task) else { return nil }
        return task
    }

    /// What the Care tab and NotificationPlanner show: not archived, and not
    /// left behind by plants that were all combined or split away.
    private static func onCareList(_ task: CareTask) -> Bool {
        !task.isArchived && task.isRelevant
    }

    /// "done today by partner" when its latest entry is from today.
    private static func doneToday(_ task: CareTask, _ context: ToolContext) -> String? {
        guard CareSchedule.canUndoDone(task, now: context.now, calendar: context.calendar) else { return nil }
        let by = AssistantSnapshot.who(task.lastLog?.doneBy, myName: context.myName)
        return "done today" + (by.map { " by \($0)" } ?? "")
    }

    /// The plant's other (non-watering) reminder with this name, any case.
    private static func sameName(_ name: String, on plant: Plant) -> CareTask? {
        plant.activeTasks.first { !$0.isWatering && ($0.name ?? "").caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func hasInterval(_ task: CareTask, _ count: Int, _ unit: IntervalUnit) -> Bool {
        Int(task.intervalCount) == count && task.unit == unit
    }

    /// Where `CareSchedule.snooze` will put it, for the row's detail line only.
    private static func snoozedDue(_ task: CareTask, days: Int, _ context: ToolContext) -> Date {
        let today = context.calendar.startOfDay(for: context.now)
        let base = max(today, CareSchedule.nextDue(for: task, calendar: context.calendar) ?? today)
        return context.calendar.date(byAdding: .day, value: days, to: base) ?? base
    }

    private static func nextDueString(_ task: CareTask, _ context: ToolContext) -> String {
        CareSchedule.nextDue(for: task, calendar: context.calendar)
            .map { AssistantSnapshot.dayString($0, calendar: context.calendar) } ?? "not scheduled"
    }

    /// The reminder's own name, as the snapshot gives it ("Water", "Fertilize").
    static func reminderName(_ task: CareTask) -> String {
        task.isWatering ? (task.name ?? task.wateringMedium.careTaskName) : (task.name ?? "Care task")
    }

    /// "for Fern, Ivy", or "(whole household)" for a reminder with no plants.
    static func plantsPhrase(_ task: CareTask) -> String {
        let names = task.activePlants.map(\.displayName)
        return names.isEmpty ? "(whole household)" : "for " + names.joined(separator: ", ")
    }

    /// The reminder and who it's for: "Water Fern", "Fertilize for Fern".
    static func label(_ task: CareTask) -> String {
        let names = task.activePlants.map(\.displayName)
        if task.isWatering, !names.isEmpty { return reminderName(task) + " " + names.joined(separator: ", ") }
        return reminderName(task) + " " + plantsPhrase(task)
    }
}
