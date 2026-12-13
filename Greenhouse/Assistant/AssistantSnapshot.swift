import CoreData

/// What the assistant knows about the household, sent with every request.
///
/// Privacy: no ZIP, no photos, no household name, no notes or locations
/// (free text that can hold anything), and no people's names. Who did
/// something is only "you" (this phone's name) or "partner".
struct AssistantSnapshot: Encodable, Equatable {
    struct TaskInfo: Encodable, Equatable {
        let ref: String
        let name: String
        /// "7 day", "2 week", "once".
        let every: String
        /// yyyy-MM-dd; nil when it has no schedule.
        let nextDue: String?
        /// "overdue 2 days", "due today", "in 3 days".
        let status: String?
        let isWatering: Bool
        let snoozedUntil: String?
        let lastDone: String?
        /// "you" or "partner".
        let lastBy: String?

        enum CodingKeys: String, CodingKey {
            case ref, name, every, status
            case nextDue = "next_due"
            case isWatering = "is_watering"
            case snoozedUntil = "snoozed_until"
            case lastDone = "last_done"
            case lastBy = "last_by"
        }
    }

    struct PlantInfo: Encodable, Equatable {
        let ref: String
        let name: String
        let species: String?
        let commonName: String?
        /// soil, water, leca, sphagnum.
        let medium: String
        /// indoor, outdoor, seasonal.
        let setting: String
        let light: String?
        let tasks: [TaskInfo]

        enum CodingKeys: String, CodingKey {
            case ref, name, species, medium, setting, light, tasks
            case commonName = "common_name"
        }
    }

    struct ProjectInfo: Encodable, Equatable {
        let ref: String
        let title: String
        /// "planned" or "in progress".
        let state: String
        let plantRefs: [String]
        /// 0 means no budget set.
        let budget: Double
        let suppliesCost: Double
        let stepsDone: Int
        let stepsTotal: Int

        enum CodingKeys: String, CodingKey {
            case ref, title, state, budget
            case plantRefs = "plant_refs"
            case suppliesCost = "supplies_cost"
            case stepsDone = "steps_done"
            case stepsTotal = "steps_total"
        }
    }

    let today: String
    let weekday: String
    /// Northern-hemisphere season by month (USDA zones are US).
    let season: String
    let hardinessZone: String?
    let currency: String
    let plants: [PlantInfo]
    /// Tasks for no plant in particular ("clean the grow lights").
    let householdTasks: [TaskInfo]
    /// Plant refs whose watering is due today or overdue, most overdue first:
    /// the same plants, in the same order, Siri names.
    let needsWaterToday: [String]
    let openProjects: [ProjectInfo]
    /// True when plants were left out to stay under the size limit.
    let truncated: Bool?

    enum CodingKeys: String, CodingKey {
        case today, weekday, season, currency, plants, truncated
        case hardinessZone = "hardiness_zone"
        case householdTasks = "household_tasks"
        case needsWaterToday = "needs_water_today"
        case openProjects = "open_projects"
    }

    /// The Worker turns away a snapshot over 24 KB.
    static let maxBytes = 24 * 1024

    // MARK: Building

    static func build(
        household: Household,
        refs: RefTable,
        myName: String?,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> AssistantSnapshot {
        let plants = (household.plants ?? []).filter(\.isActive).sorted {
            if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
            return ($0.uuid?.uuidString ?? "") < ($1.uuid?.uuidString ?? "")
        }
        // Refs in a steady order, so the first snapshot numbers plants by name.
        for plant in plants { _ = refs.ref(for: plant) }

        func taskInfo(_ task: CareTask) -> TaskInfo {
            let due = CareSchedule.nextDue(for: task, calendar: calendar)
            let last = task.lastLog
            return TaskInfo(
                ref: refs.ref(for: task),
                name: task.isWatering ? (task.name ?? task.wateringMedium.careTaskName) : task.title,
                every: task.unit == .once ? "once" : "\(task.intervalCount) \(task.unit.rawValue)",
                nextDue: due.map { dayString($0, calendar: calendar) },
                status: due.map { statusPhrase(CareSchedule.status(nextDue: $0, now: now, calendar: calendar)) },
                isWatering: task.isWatering,
                snoozedUntil: task.snoozedUntil.map { dayString($0, calendar: calendar) },
                lastDone: last?.doneAt.map { dayString($0, calendar: calendar) },
                lastBy: last.flatMap { who($0.doneBy, myName: myName) }
            )
        }

        let plantInfos = plants.map { plant in
            PlantInfo(
                ref: refs.ref(for: plant),
                name: plant.displayName,
                species: plant.scientificName,
                commonName: plant.commonName,
                medium: plant.mediumValue.rawValue,
                setting: plant.settingValue.rawValue,
                light: plant.lightSourceValue?.label,
                tasks: plant.activeTasks.map(taskInfo)
            )
        }

        let householdTasks = (household.tasks ?? [])
            .filter { !$0.isArchived && ($0.plants ?? []).isEmpty }
            .sorted { ($0.createdAt ?? .distantPast, $0.uuid?.uuidString ?? "") < ($1.createdAt ?? .distantPast, $1.uuid?.uuidString ?? "") }
            .map(taskInfo)

        let projects = Plans.open(household.projects ?? []).map { project in
            let steps = Plans.stepProgress(of: project)
            let projectPlants = (project.plants ?? []).filter(\.isActive).sorted { $0.displayName < $1.displayName }
            return ProjectInfo(
                ref: refs.ref(for: project),
                title: project.title ?? "Untitled project",
                state: Plans.state(of: project) == .inProgress ? "in progress" : "planned",
                plantRefs: projectPlants.map { refs.ref(for: $0) },
                budget: project.budget,
                suppliesCost: Plans.estimatedCost(of: project),
                stepsDone: steps.done,
                stepsTotal: steps.total
            )
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "EEEE"

        let zone = household.hardinessZone?.trimmingCharacters(in: .whitespaces)
        var snapshot = AssistantSnapshot(
            today: dayString(now, calendar: calendar),
            weekday: formatter.string(from: now),
            season: season(of: now, calendar: calendar),
            hardinessZone: zone?.isEmpty == false ? zone : nil,
            currency: Plans.currencyCode,
            plants: plantInfos,
            householdTasks: householdTasks,
            needsWaterToday: needsWaterToday(in: household, now: now, calendar: calendar).map { refs.ref(for: $0) },
            openProjects: projects,
            truncated: nil
        )
        snapshot.trimToFit()
        return snapshot
    }

    /// The plants that need water today, in Siri's order: built from the same
    /// watering tasks and due status `SiriAnswers.needsWaterToday` reads.
    static func needsWaterToday(in household: Household, now: Date = .now, calendar: Calendar = .current) -> [Plant] {
        var due: [(plant: Plant, overdueDays: Int)] = []
        var seen = Set<NSManagedObjectID>()
        for task in SiriAnswers.wateringTasks(in: household) {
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
        return due.map(\.plant)
    }

    // MARK: Encoding

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data()
    }

    /// Drops plants from the end (keeping any that need water today) until the
    /// snapshot fits the Worker's limit, and says so.
    private mutating func trimToFit() {
        guard encoded().count > Self.maxBytes else { return }
        let keep = Set(needsWaterToday)
        var kept = plants
        while encoded().count > Self.maxBytes, let index = kept.lastIndex(where: { !keep.contains($0.ref) }) {
            kept.remove(at: index)
            self = with(plants: kept)
        }
    }

    private func with(plants: [PlantInfo]) -> AssistantSnapshot {
        AssistantSnapshot(today: today, weekday: weekday, season: season, hardinessZone: hardinessZone, currency: currency,
                          plants: plants, householdTasks: householdTasks, needsWaterToday: needsWaterToday,
                          openProjects: openProjects, truncated: true)
    }

    // MARK: Pieces

    /// "you" when the log carries this phone's name, "partner" for any other
    /// name, nil when nobody signed it. Never the name itself.
    static func who(_ doneBy: String?, myName: String?) -> String? {
        guard let doneBy = doneBy?.trimmingCharacters(in: .whitespaces), !doneBy.isEmpty else { return nil }
        let mine = myName?.trimmingCharacters(in: .whitespaces) ?? ""
        return !mine.isEmpty && doneBy.caseInsensitiveCompare(mine) == .orderedSame ? "you" : "partner"
    }

    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func statusPhrase(_ status: DueStatus) -> String {
        switch status {
        case .overdue(let days): days == 1 ? "overdue 1 day" : "overdue \(days) days"
        case .today: "due today"
        case .upcoming(let days): days == 1 ? "due tomorrow" : "in \(days) days"
        }
    }

    static func season(of date: Date, calendar: Calendar) -> String {
        switch calendar.component(.month, from: date) {
        case 3...5: "spring"
        case 6...8: "summer"
        case 9...11: "fall"
        default: "winter"
        }
    }
}
