import CoreData
import Foundation

/// What Siri says. Kept apart from the App Intents so the wording can be
/// tested: when a plant needs water, logging it as watered, and what needs
/// water today. Water-grown plants get "change the water" wording.
enum SiriAnswers {
    // MARK: When do I water

    static func whenToWater(
        _ plant: Plant,
        viewer: String?,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard let task = plant.wateringTask, let due = CareSchedule.nextDue(for: task, calendar: calendar) else {
            return noSchedule(plant)
        }
        let name = spokenName(plant)
        let soil = plant.mediumValue == .soil
        var sentence: String
        switch CareSchedule.status(nextDue: due, now: now, calendar: calendar) {
        case .overdue(let days):
            sentence = "\(name.capitalizedFirst)'s \(soil ? "water" : "water change") was due \(count(days, "day")) ago."
        default:
            let when = dayPhrase(due, now: now, calendar: calendar, locale: locale)
            sentence = soil ? "Water \(name) \(when)." : "Change \(possessive(name)) water \(when)."
        }
        if let last = task.lastLog, let doneAt = last.doneAt {
            let ago = agoPhrase(doneAt, now: now, calendar: calendar)
            switch who(last.doneBy, viewer: viewer) {
            case let person?: sentence += " \(person) \(soil ? "watered it" : "changed its water") \(ago)."
            case nil: sentence += soil ? " It was watered \(ago)." : " Its water was changed \(ago)."
            }
        }
        return sentence
    }

    // MARK: Mark watered

    struct MarkOutcome {
        let dialog: String
        /// The new entry, or nil when nothing was logged (no schedule, or
        /// already done today).
        let log: CareLog?
        var logged: Bool { log != nil }
    }

    /// Logs the plant's watering like the Done circle does. Twice in one day
    /// is almost always both people saying it, so the second time only says
    /// who already did it. A snooze is dropped and the schedule restarts from
    /// today (the Done circle's default answer).
    static func markWatered(
        _ plant: Plant,
        by name: String,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current,
        household: Household,
        context: NSManagedObjectContext,
        persistence: Persistence = .shared
    ) -> MarkOutcome {
        guard let task = plant.wateringTask else { return MarkOutcome(dialog: noSchedule(plant), log: nil) }
        let soil = plant.mediumValue == .soil
        let plantName = spokenName(plant)

        if CareSchedule.canUndoDone(task, now: now, calendar: calendar) {
            let what = soil ? "watered \(plantName)" : "changed \(possessive(plantName)) water"
            let dialog: String = switch who(task.lastLog?.doneBy, viewer: name) {
            case let person?: "\(person) already \(what) today."
            case nil: soil ? "\(plantName.capitalizedFirst) was already watered today."
                : "\(possessive(plantName).capitalizedFirst) water was already changed today."
            }
            return MarkOutcome(dialog: dialog, log: nil)
        }

        let log = CareSchedule.markDone(task, by: name, at: now, household: household, context: context, persistence: persistence)
        // One watering reminder can cover several plants (after a Combine);
        // logging it waters all of them, so say so.
        let names = task.activePlants.map(spokenName)
        var dialog: String
        if names.count > 1 {
            let list = joined(names, locale: locale)
            dialog = soil ? "Done, watered \(list)." : "Done, changed the water for \(list)."
        } else {
            dialog = soil ? "Done, \(plantName) is watered." : "Done, \(possessive(plantName)) water is changed."
        }
        if task.unit != .once, let next = CareSchedule.nextDue(for: task, calendar: calendar) {
            dialog += " Next time is \(dayPhrase(next, now: now, calendar: calendar, locale: locale))."
        }
        return MarkOutcome(dialog: dialog, log: log)
    }

    // MARK: What needs water today

    static func plantsNeedingWater(
        in tasks: [CareTask], now: Date = .now, calendar: Calendar = .current
    ) -> [(plant: Plant, overdueDays: Int)] {
        var due: [(plant: Plant, overdueDays: Int)] = []
        var seen = Set<NSManagedObjectID>()
        for task in tasks {
            guard let status = CareSchedule.status(of: task, now: now, calendar: calendar), status.needsAttention else { continue }
            let days = if case .overdue(let days) = status { days } else { 0 }
            for plant in task.activePlants where seen.insert(plant.objectID).inserted {
                due.append((plant, days))
            }
        }
        due.sort {
            if $0.overdueDays != $1.overdueDays { return $0.overdueDays > $1.overdueDays }
            if $0.plant.displayName != $1.plant.displayName { return $0.plant.displayName < $1.plant.displayName }
            return ($0.plant.uuid?.uuidString ?? "") < ($1.plant.uuid?.uuidString ?? "")
        }
        return due
    }

    static func needsWaterToday(
        in household: Household,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let tasks = wateringTasks(in: household)
        let due = plantsNeedingWater(in: tasks, now: now, calendar: calendar)

        guard !due.isEmpty else {
            var answer = "Nothing needs water today."
            if let next = CareAgenda.nextUp(in: tasks, now: now, calendar: calendar),
               let plant = next.activePlants.first,
               let date = CareSchedule.nextDue(for: next, calendar: calendar) {
                answer += " Next up is \(plant.displayName), \(dayPhrase(date, now: now, calendar: calendar, locale: locale))."
            }
            return answer
        }

        let names = due.map(\.plant.displayName)
        var answer = due.count == 1
            ? "1 plant needs water today: \(names[0])."
            : "\(due.count) plants need water today: \(joined(names, locale: locale))."
        let overdue = due.filter { $0.overdueDays > 0 }.map(\.plant.displayName)
        switch overdue.count {
        case 0: break
        case due.count: answer += due.count == 1 ? " It's been waiting a bit." : due.count == 2 ? " They've both been waiting a bit." : " They've all been waiting a bit."
        case 1: answer += " \(overdue[0]) has been waiting a bit."
        default: answer += " \(joined(overdue, locale: locale)) have been waiting a bit."
        }
        return answer
    }

    /// Watering reminders that still belong to a plant on the home screen.
    static func wateringTasks(in household: Household) -> [CareTask] {
        (household.tasks ?? []).filter { $0.isWatering && !$0.isArchived && !$0.activePlants.isEmpty }
    }

    // MARK: Pieces

    /// "today", "tomorrow", "in 4 days, on Sunday", "in 12 days, on December 14".
    static func dayPhrase(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        switch CareSchedule.status(nextDue: date, now: now, calendar: calendar) {
        case .today: return "today"
        case .upcoming(1): return "tomorrow"
        case .overdue(let days): return "\(count(days, "day")) ago"
        case .upcoming(let days):
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            if days <= 7 { formatter.dateFormat = "EEEE" } else { formatter.setLocalizedDateFormatFromTemplate("MMMMd") }
            return "in \(days) days, on \(formatter.string(from: date))"
        }
    }

    /// A nickname is said as is ("Holly"); a species name gets "the" ("the Wax plant").
    static func spokenName(_ plant: Plant) -> String {
        if let nickname = plant.nickname?.trimmingCharacters(in: .whitespaces), !nickname.isEmpty { return nickname }
        return "the \(plant.displayName)"
    }

    private static func noSchedule(_ plant: Plant) -> String {
        "\(spokenName(plant).capitalizedFirst) doesn't have a watering schedule yet. You can add one on its page in Greenhouse."
    }

    /// Who logged it: "You" when it was this phone's name, nil when nobody signed it.
    private static func who(_ doneBy: String?, viewer: String?) -> String? {
        guard let doneBy = doneBy?.trimmingCharacters(in: .whitespaces), !doneBy.isEmpty else { return nil }
        if let viewer, doneBy.caseInsensitiveCompare(viewer.trimmingCharacters(in: .whitespaces)) == .orderedSame { return "You" }
        return doneBy
    }

    private static func agoPhrase(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "today"
        case 1: return "yesterday"
        default: return "\(days) days ago"
        }
    }

    private static func possessive(_ name: String) -> String { name + "'s" }

    private static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }

    private static func joined(_ items: [String], locale: Locale) -> String {
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: items) ?? items.joined(separator: ", ")
    }
}
