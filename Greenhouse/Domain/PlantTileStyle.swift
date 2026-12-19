import Foundation

/// What a Plants-tab tile shows that doesn't come straight from the plant:
/// its photo height and its watering chip.
enum PlantTileStyle {
    /// The masonry's tile photo heights, in points.
    static let photoHeights: [CGFloat] = [150, 166, 182, 198, 214]

    /// A photo height that varies from tile to tile but never changes for a
    /// plant, so the grid doesn't reshuffle between launches or phones. It's
    /// worked out from the plant's id (summing its bytes; Swift's own hashing
    /// is seeded differently on every launch).
    static func photoHeight(forID id: UUID?) -> CGFloat {
        guard let id else { return photoHeights[2] }
        let sum = withUnsafeBytes(of: id.uuid) { $0.reduce(0) { $0 &+ Int($1) } }
        return photoHeights[sum % photoHeights.count]
    }

    /// Room under the photo for the name and Latin name, used only to decide
    /// which column a tile goes in. A fixed number (not the real text height)
    /// so the columns never change with the text size.
    static let labelAllowance: CGFloat = 56

    /// A tile's height as far as column placement cares.
    static func estimatedHeight(forID id: UUID?) -> CGFloat {
        photoHeight(forID: id) + labelAllowance
    }
}

/// Which column each tile goes in: the shortest one so far, ties to the left,
/// with later columns starting `stagger` lower. Worked out from the tiles'
/// estimated heights alone, so it's the same on every launch and phone.
enum MasonryColumns {
    static func assign(heights: [CGFloat], columns: Int, stagger: CGFloat, spacing: CGFloat) -> [[Int]] {
        let count = max(1, columns)
        var bottoms = (0..<count).map { $0 == 0 ? CGFloat(0) : stagger }
        var result = Array(repeating: [Int](), count: count)
        for (index, height) in heights.enumerated() {
            let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            result[column].append(index)
            bottoms[column] += height + spacing
        }
        return result
    }
}

/// The chip at the top-left of a tile: sky when watering is due, leaf when
/// it's later, deeper sky for earlier dates.
struct WateringChip: Equatable {
    enum Tone: Equatable { case due, later, overdue }

    let label: String
    /// For a tile too narrow for `label` ("207d", "Due", "in 3d").
    let shortLabel: String
    let tone: Tone
    /// An SF Symbol: a droplet for soil, a different one for changing water.
    var icon = GrowMedium.soil.careIcon

    /// A soil plant's chip is "Water today" / "Tomorrow" / "In 4 days"; a
    /// water-, LECA- or sphagnum-grown one reads "Change water today" /
    /// "Change water tomorrow" / "Change water in 4 days". Overdue and the
    /// narrow-tile short labels say the same for every medium.
    static func make(for task: CareTask, medium: GrowMedium, now: Date = .now) -> WateringChip? {
        if CareSchedule.isSnoozed(task, now: now), let until = task.snoozedUntil {
            let weekday = until.formatted(.dateTime.weekday(.abbreviated))
            return WateringChip(label: "Snoozed · \(weekday)", shortLabel: "Snoozed", tone: .later, icon: "moon.zzz")
        }
        return make(for: CareSchedule.status(of: task, now: now), medium: medium)
    }

    static func make(for status: DueStatus?, medium: GrowMedium = .soil) -> WateringChip? {
        let soil = medium == .soil
        let icon = medium.careIcon
        switch status {
        case nil: return nil
        case .overdue(let days)?:
            return WateringChip(label: DueStatus.overdue(days: days).label, shortLabel: "\(days)d", tone: .overdue, icon: icon)
        case .today?:
            return WateringChip(label: soil ? "Water today" : "\(medium.careTaskName) today", shortLabel: "Due", tone: .due, icon: icon)
        case .upcoming(1)?:
            return WateringChip(label: soil ? "Tomorrow" : "\(medium.careTaskName) tomorrow", shortLabel: "in 1d", tone: .later, icon: icon)
        case .upcoming(let days)?:
            return WateringChip(label: soil ? "In \(days) days" : "\(medium.careTaskName) in \(days) days", shortLabel: "in \(days)d", tone: .later, icon: icon)
        }
    }
}

/// The grey line under a tile's names: how long since the plant was last
/// watered (or its water changed), so the chip's "In 4 days" has context.
enum LastWatered {
    /// Whole calendar days from the last time it was done to today; nil if
    /// never done. A log stamped slightly in the future (the other phone's
    /// clock) counts as today.
    static func days(since doneAt: Date?, now: Date = .now, calendar: Calendar = .current) -> Int? {
        guard let doneAt else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: doneAt), to: calendar.startOfDay(for: now)).day ?? 0
        return max(0, days)
    }

    /// "Watered today" / "Watered yesterday" / "Watered 5d ago"; for a
    /// water-, LECA- or sphagnum-grown plant, "Water changed …".
    static func label(days: Int, medium: GrowMedium = .soil) -> String {
        "\(medium == .soil ? "Watered" : "Water changed") \(when(days, short: true))"
    }

    /// For VoiceOver and the long-press menu: "last watered 5 days ago",
    /// "water last changed yesterday".
    static func spoken(days: Int, medium: GrowMedium = .soil) -> String {
        "\(medium == .soil ? "last watered" : "water last changed") \(when(days, short: false))"
    }

    private static func when(_ days: Int, short: Bool) -> String {
        switch days {
        case ...0: "today"
        case 1: "yesterday"
        default: short ? "\(days)d ago" : "\(days) days ago"
        }
    }
}
