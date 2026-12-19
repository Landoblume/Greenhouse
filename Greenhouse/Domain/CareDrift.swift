import Foundation

struct DriftSuggestion: Equatable {
    let days: Int
    var cadence: String { days == 1 ? "every day" : "every \(days) days" }
}

enum CareDrift {
    /// Real gaps in days between completions, newest first, at most 5. Several
    /// logs on one day (a double tap, an undo and redo) count as one, so they
    /// don't show up as zero-day gaps. Empty with fewer than two done days.
    static func recentGaps(of task: CareTask, calendar: Calendar, limit: Int = 5, through now: Date = .distantFuture) -> [Int] {
        let days = Set((task.logs ?? []).compactMap { log -> Date? in
            guard let date = log.doneAt, date <= now else { return nil }
            return calendar.startOfDay(for: date)
        })
            .sorted(by: >)
            .prefix(limit + 1)
        let list = Array(days)
        guard list.count > 1 else { return [] }
        return (0..<(list.count - 1)).map {
            calendar.dateComponents([.day], from: list[$0 + 1], to: list[$0]).day ?? 0
        }
    }

    static func average(_ gaps: [Int]) -> Double? {
        guard !gaps.isEmpty else { return nil }
        return Double(gaps.reduce(0, +)) / Double(gaps.count)
    }

    static func suggestion(for task: CareTask, now: Date = .now) -> DriftSuggestion? {
        // Match CareSchedule's approximate month for comparisons only.
        let multiplier = switch task.unit {
        case .day: 1
        case .week: 7
        case .month: 30
        case .once: 0
        }
        let interval = Int(task.intervalCount) * multiplier
        guard interval > 0 else { return nil }
        let gaps = recentGaps(of: task, calendar: .current, limit: 3, through: now)
        guard gaps.count == 3,
              gaps.allSatisfy({ $0 > interval }) || gaps.allSatisfy({ $0 < interval }),
              let mean = average(gaps) else { return nil }
        let difference = abs(mean - Double(interval))
        guard difference >= 2, difference * 5 >= Double(interval) else { return nil }
        return DriftSuggestion(days: Int(mean.rounded()))
    }
}

enum DriftPreferences {
    static func shouldAsk(_ task: CareTask, defaults: UserDefaults = .standard) -> Bool {
        guard let id = task.uuid, !defaults.bool(forKey: SettingsKey.driftNever(id)) else { return false }
        guard let kept = defaults.object(forKey: SettingsKey.driftKeep(id)) as? Int else { return true }
        return (task.logs?.count ?? 0) >= kept + 3
    }

    static func keep(_ task: CareTask, defaults: UserDefaults = .standard) {
        guard let id = task.uuid else { return }
        defaults.set(task.logs?.count ?? 0, forKey: SettingsKey.driftKeep(id))
    }

    static func neverAsk(_ task: CareTask, defaults: UserDefaults = .standard) {
        guard let id = task.uuid else { return }
        defaults.set(true, forKey: SettingsKey.driftNever(id))
    }
}
