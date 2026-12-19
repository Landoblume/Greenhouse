import CoreData

/// Staple (combine) and split plants, and read their family tree.
///
/// A plant record is an identity over time. Stapling retires the inputs and
/// creates one new plant; splitting retires the parent and creates several.
/// Taking a cutting creates a new plant and leaves the parent as it is.
/// Since v1.3.9 the app only offers combining and cuttings; split stays so
/// plants split earlier still read correctly.
/// Photos and logs stay on the plant they were recorded on, and a plant's
/// timeline is its own photos plus its ancestors'.
enum Lineage {
    // MARK: - Changes

    @discardableResult
    static func staple(
        _ plants: [Plant],
        nickname: String?,
        date: Date = .now,
        household: Household,
        context: NSManagedObjectContext,
        persistence: Persistence = .shared
    ) -> Plant {
        precondition(plants.count >= 2, "Stapling needs at least two plants")
        let event = makeEvent(.staple, date: date, household: household, context: context, persistence: persistence)
        let merged = makeChild(of: plants[0], nickname: nickname, date: date, household: household, context: context, persistence: persistence)
        // Keeps the picture of the plant you combined from.
        merged.coverPhotoID = PlantPhotos.cover(for: plants[0])?.uuid
        merged.producedBy = event
        for plant in plants {
            plant.statusValue = .stapled
            plant.consumedBy = event
        }
        CareSchedule.transferTasks(from: plants, to: [merged], date: date, household: household, context: context, persistence: persistence)
        Collections.inherit(from: plants, to: [merged])
        // Grown in what they all were grown in; Soil when they differ.
        let media = Set(plants.map(\.mediumValue))
        GrowMedium.apply(media.count == 1 ? media.first ?? .soil : .soil, to: merged)
        return merged
    }

    /// Deletes a plant for everyone in the household, with its photos and the
    /// reminders that were only for it. The hidden originals it was stapled or
    /// split from go too, unless another plant still comes from them (the
    /// other half of a split), so no history is left pointing at nothing.
    static func delete(_ plant: Plant, context: NSManagedObjectContext) {
        var doomed: Set<Plant> = [plant]
        var queue = [plant]
        while let next = queue.popLast() {
            for parent in next.producedBy?.inputs ?? [] where !doomed.contains(parent) {
                let descendants = (parent.consumedBy?.outputs ?? []).union(parent.cuttings ?? [])
                if descendants.isSubset(of: doomed) {
                    doomed.insert(parent)
                    queue.append(parent)
                }
            }
        }
        let events = doomed.compactMap(\.producedBy) + doomed.compactMap(\.consumedBy)
        for event in Set(events) where (event.outputs ?? []).isSubset(of: doomed) {
            context.delete(event)
        }
        let tasks = doomed.flatMap { $0.tasks ?? [] }
        for task in Set(tasks) where (task.plants ?? []).isSubset(of: doomed) {
            context.delete(task)
        }
        for doomedPlant in doomed { context.delete(doomedPlant) }
    }

    @discardableResult
    static func split(
        _ parent: Plant,
        names: [String],
        date: Date = .now,
        household: Household,
        context: NSManagedObjectContext,
        persistence: Persistence = .shared
    ) -> [Plant] {
        precondition(names.count >= 2, "Splitting needs at least two new plants")
        let event = makeEvent(.split, date: date, household: household, context: context, persistence: persistence)
        let children = names.map { name in
            let child = makeChild(of: parent, nickname: name, date: date, household: household, context: context, persistence: persistence)
            child.coverPhotoID = PlantPhotos.cover(for: parent)?.uuid
            child.producedBy = event
            return child
        }
        parent.statusValue = .split
        parent.consumedBy = event
        CareSchedule.transferTasks(from: [parent], to: children, date: date, household: household, context: context, persistence: persistence)
        Collections.inherit(from: [parent], to: children)
        return children
    }

    /// A new plant started from `parent`, which stays active. The cutting
    /// counts from the day it was taken and joins the parent's collections.
    /// Its main reminder follows what it's grown in: "Change water" every 21
    /// days for water, LECA or sphagnum, and for soil the parent's watering
    /// schedule (or the species default when the parent isn't in soil, since
    /// its 21 days are for changing water). A photo becomes the cutting's
    /// first photo and its main photo.
    @discardableResult
    static func takeCutting(
        from parent: Plant,
        nickname: String?,
        date: Date = .now,
        medium: GrowMedium = .soil,
        photo: Data? = nil,
        household: Household,
        context: NSManagedObjectContext,
        persistence: Persistence = .shared
    ) -> Plant {
        let cutting = makeChild(of: parent, nickname: nickname, date: date, household: household, context: context, persistence: persistence)
        cutting.cuttingOf = parent
        cutting.mediumValue = medium
        var count = medium.defaultIntervalDays ?? 7
        var unit = IntervalUnit.day
        if medium == .soil {
            if parent.mediumValue == .soil, let watering = parent.wateringTask {
                count = Int(watering.intervalCount)
                unit = watering.unit
            } else {
                count = parent.species?.waterDays ?? 7
            }
        }
        let firstDue = CareSchedule.addInterval(count, unit, to: Calendar.current.startOfDay(for: date))
        CareSchedule.makeTask(name: medium.careTaskName, count: count, unit: unit, firstDue: firstDue, isWatering: true,
                              plants: [cutting], household: household, context: context, persistence: persistence)
        Collections.inherit(from: [parent], to: [cutting])
        if let photo {
            PlantFactory.addPhoto(photo, takenAt: date, to: cutting, household: household, context: context, persistence: persistence)
        }
        return cutting
    }

    static let cuttingCounts = 1...12

    @discardableResult
    static func takeCuttings(
        from parent: Plant,
        count: Int,
        nickname: String?,
        date: Date = .now,
        medium: GrowMedium = .soil,
        photo: Data? = nil,
        household: Household,
        context: NSManagedObjectContext,
        persistence: Persistence = .shared
    ) -> [Plant] {
        let quantity = min(max(count, cuttingCounts.lowerBound), cuttingCounts.upperBound)
        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmed.isEmpty ? CuttingDefaults.name(for: parent) : trimmed
        return (1...quantity).map { index in
            let name = quantity == 1 ? nickname : "\(base) \(index)"
            return takeCutting(from: parent, nickname: name, date: date, medium: medium, photo: photo,
                               household: household, context: context, persistence: persistence)
        }
    }

    /// Links a plant that was added on its own as a cutting of another (nil
    /// unlinks it). Returns false and changes nothing when that would make a
    /// loop, like a plant being a cutting of its own cutting.
    @discardableResult
    static func setCuttingParent(of plant: Plant, to parent: Plant?) -> Bool {
        if let parent, parent == plant || origins(of: parent).contains(plant) { return false }
        plant.cuttingOf = parent
        return true
    }

    /// Plants the Edit screen offers as "Cutting of": any other plant in the
    /// household that doesn't itself come from this one, same species first.
    static func cuttingParentChoices(for plant: Plant, in household: Household) -> [Plant] {
        (household.plants ?? [])
            .filter { $0 != plant && !origins(of: $0).contains(plant) }
            .sorted { a, b in
                let aSame = a.scientificName == plant.scientificName
                let bSame = b.scientificName == plant.scientificName
                if aSame != bSame { return aSame }
                if a.isActive != b.isActive { return a.isActive }
                return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
    }

    private static func makeEvent(
        _ kind: LineageKind, date: Date, household: Household,
        context: NSManagedObjectContext, persistence: Persistence
    ) -> LineageEvent {
        let event = persistence.insert(LineageEvent.self, alongside: household, in: context)
        event.uuid = UUID()
        event.kind = kind.rawValue
        event.date = date
        event.household = household
        return event
    }

    /// A new plant that inherits species, setting, location and light from `template`.
    private static func makeChild(
        of template: Plant, nickname: String?, date: Date, household: Household,
        context: NSManagedObjectContext, persistence: Persistence
    ) -> Plant {
        let plant = persistence.insert(Plant.self, alongside: household, in: context)
        plant.uuid = UUID()
        plant.createdAt = date
        plant.acquiredDate = date
        plant.scientificName = template.scientificName
        plant.commonName = template.commonName
        plant.catalogID = template.catalogID
        plant.setting = template.setting
        plant.location = template.location
        plant.lightSource = template.lightSource
        let trimmed = nickname?.trimmingCharacters(in: .whitespaces) ?? ""
        plant.nickname = trimmed.isEmpty ? nil : trimmed
        plant.statusValue = .active
        plant.household = household
        return plant
    }

    // MARK: - Reading the tree

    /// The plants that went into this one, oldest first.
    static func parents(of plant: Plant) -> [Plant] {
        sortedByAcquired(plant.producedBy?.inputs ?? [])
    }

    /// Every plant this one was combined or split from, nearest first,
    /// without repeats. Their photos and milestones show on this plant.
    static func ancestors(of plant: Plant) -> [Plant] {
        walkUp(from: plant, parents(of:))
    }

    /// Ancestors plus the plants it was taken as a cutting of (and theirs),
    /// for keeping the family tree free of loops.
    static func origins(of plant: Plant) -> [Plant] {
        walkUp(from: plant) { parents(of: $0) + [$0.cuttingOf].compactMap { $0 } }
    }

    private static func walkUp(from plant: Plant, _ step: (Plant) -> [Plant]) -> [Plant] {
        var result: [Plant] = []
        var seen: Set<NSManagedObjectID> = [plant.objectID]
        var queue = step(plant)
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard seen.insert(next.objectID).inserted else { continue }
            result.append(next)
            queue.append(contentsOf: step(next))
        }
        return result
    }

    /// The earliest acquired date among the plant and what it was combined or
    /// split from: how long you've had it. A cutting counts from the day it was
    /// taken, not from its parent; combine it back with that parent and the
    /// combined plant counts from the parent's date.
    static func effectiveAcquiredDate(of plant: Plant) -> Date? {
        ([plant] + ancestors(of: plant)).compactMap(\.acquiredDate).min()
    }

    struct TimelinePhoto: Identifiable {
        let photo: Photo
        /// The plant the photo was taken of; differs from the viewed plant for
        /// photos inherited from an ancestor.
        let source: Plant
        var id: NSManagedObjectID { photo.objectID }
    }

    /// This plant's photos plus its ancestors', oldest first. Photos with the
    /// same date are ordered by id, so the order (and the main photo picked
    /// from it) is the same on every launch and on both phones.
    static func timeline(for plant: Plant) -> [TimelinePhoto] {
        ([plant] + ancestors(of: plant))
            .flatMap { source in (source.photos ?? []).map { TimelinePhoto(photo: $0, source: source) } }
            .sorted { a, b in
                let aDate = a.photo.takenAt ?? .distantPast
                let bDate = b.photo.takenAt ?? .distantPast
                if aDate != bDate { return aDate < bDate }
                return (a.photo.uuid?.uuidString ?? "") < (b.photo.uuid?.uuidString ?? "")
            }
    }

    /// e.g. "Combined from Aloe vera (acq. Mar 26, 2026) + Aloe vera (acq. Jul 24, 2026) on Oct 17, 2026"
    static func summary(of event: LineageEvent) -> String {
        let date = event.date.map(format) ?? "an unknown date"
        let inputs = sortedByAcquired(event.inputs ?? [])
        switch event.kindValue {
        case .staple:
            let names = inputs.map { "\($0.displayName) (acq. \($0.acquiredDate.map(format) ?? "?"))" }
            return "Combined from \(names.joined(separator: " + ")) on \(date)"
        case .split:
            return "Split from \(inputs.first?.displayName ?? "a plant") on \(date)"
        }
    }

    struct HistoryLine: Identifiable {
        let id = UUID()
        let depth: Int
        let text: String
        /// Set when the line names a plant you can open.
        let plant: Plant?
        /// Set on a cutting link: the cutting that swiping Unlink detaches.
        var unlinks: Plant? = nil
    }

    /// The plant's story as an indented list: what it became (if retired),
    /// then where it came from, recursively, then cuttings taken from it.
    static func history(of plant: Plant) -> [HistoryLine] {
        var lines: [HistoryLine] = []
        if let retired = plant.consumedBy {
            let date = retired.date.map(format) ?? "?"
            let verb = retired.kindValue == .staple ? "Combined" : "Split"
            lines.append(HistoryLine(depth: 0, text: "\(verb) on \(date) into:", plant: nil))
            for output in sortedByAcquired(retired.outputs ?? []) {
                lines.append(HistoryLine(depth: 1, text: output.displayName, plant: output))
            }
        }
        if plant.producedBy == nil {
            if let line = cuttingLine(for: plant, depth: 0) {
                lines.append(line)
            } else {
                let acquired = plant.acquiredDate.map(format) ?? "an unknown date"
                lines.append(HistoryLine(depth: 0, text: "Acquired \(acquired)", plant: nil))
            }
        } else {
            var visited: Set<NSManagedObjectID> = []
            appendOrigin(of: plant, depth: 0, into: &lines, visited: &visited)
        }
        let cuttings = sortedByAcquired(plant.cuttings ?? [])
        if !cuttings.isEmpty {
            lines.append(HistoryLine(depth: 0, text: "Cuttings taken:", plant: nil))
            for cutting in cuttings {
                let taken = cutting.acquiredDate.map(format) ?? "?"
                lines.append(HistoryLine(depth: 1, text: "\(cutting.displayName) · \(taken)", plant: cutting, unlinks: cutting))
            }
        }
        return lines
    }

    /// e.g. "Cutting from Mom's pothos on Jul 24, 2024", linking to the parent.
    private static func cuttingLine(for plant: Plant, depth: Int) -> HistoryLine? {
        guard let parent = plant.cuttingOf else { return nil }
        let taken = plant.acquiredDate.map(format) ?? "an unknown date"
        return HistoryLine(depth: depth, text: "Cutting from \(parent.displayName) on \(taken)", plant: parent, unlinks: plant)
    }

    private static func appendOrigin(of plant: Plant, depth: Int, into lines: inout [HistoryLine], visited: inout Set<NSManagedObjectID>) {
        guard let event = plant.producedBy, visited.insert(event.objectID).inserted else { return }
        lines.append(HistoryLine(depth: depth, text: summary(of: event), plant: nil))
        for parent in sortedByAcquired(event.inputs ?? []) {
            let acquired = parent.acquiredDate.map(format) ?? "?"
            lines.append(HistoryLine(depth: depth + 1, text: "\(parent.displayName) · acq. \(acquired)", plant: parent))
            if let line = cuttingLine(for: parent, depth: depth + 2) { lines.append(line) }
            appendOrigin(of: parent, depth: depth + 2, into: &lines, visited: &visited)
        }
    }

    private static func sortedByAcquired(_ plants: Set<Plant>) -> [Plant] {
        plants.sorted { ($0.acquiredDate ?? .distantPast) < ($1.acquiredDate ?? .distantPast) }
    }

    static func format(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// What a new cutting starts as, shared by the photo card and the form.
enum CuttingDefaults {
    /// Most cuttings start in water, so that's what's picked, unless the
    /// parent isn't in soil: then the cutting starts in what it grows in.
    static func medium(for parent: Plant) -> GrowMedium {
        let parentMedium = parent.mediumValue
        return parentMedium == .soil ? .water : parentMedium
    }

    static func name(for parent: Plant) -> String { "\(parent.displayName) cutting" }
}
