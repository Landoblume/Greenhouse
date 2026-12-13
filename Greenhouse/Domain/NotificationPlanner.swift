import CoreData
import UIKit
import UserNotifications

struct PlannedNotification: Equatable {
    let id: String
    let date: Date
    let title: String
    let body: String
    /// The plant a tap should open, for photo check-ins. Travels in the
    /// notification's userInfo under `NotificationPlanner.plantIDKey`.
    var plantID: UUID? = nil
    /// The plant a tap should open, for anniversaries. Travels in userInfo
    /// under the same key, but without the check-in's camera actions, category
    /// or thumbnail.
    var opensPlantID: UUID? = nil
}

/// Turns care tasks and plant anniversaries into local notifications.
///
/// Notifications are scheduled on each phone from the shared data, so the
/// whole set is rebuilt whenever something changes: on launch, when the app
/// comes forward, after a local edit, and when the other phone's changes sync
/// in. That rebuild is what cancels your reminder after your partner already
/// watered.
enum NotificationPlanner {
    /// iOS keeps at most 64 pending notifications per app.
    static let limit = 60

    static let hourKey = "notifyHour"
    static let minuteKey = "notifyMinute"

    /// Months without a photo before a plant's check-in starts; 0 is Off.
    /// Per phone, like the reminder time.
    static let photoCheckInKey = "photoCheckInMonths"
    static let photoCheckInOptions = [0, 2, 3, 6]
    static let defaultPhotoCheckInMonths = 6
    /// Notification ids for check-ins start with this; a tap on one opens the camera.
    static let photoCheckInPrefix = "photo-"
    /// Notification ids for anniversaries start with this; a tap on one opens the plant.
    static let anniversaryPrefix = "anniversary-"
    static let plantIDKey = "plantID"
    static let photoCheckInTitle = "Photo check-in 📸"
    /// The household gets at most one check-in on each of these days
    /// (Calendar weekdays, 1 is Sunday: Tue, Thu, Sat), so about 3 a week.
    static let checkInSlotWeekdays = [3, 5, 7]
    /// How far ahead check-ins are planned. Every launch and sync plans
    /// again, so a quarter ahead is plenty.
    static let checkInWeeksAhead = 12

    static func photoCheckInMonths(in defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: photoCheckInKey) as? Int ?? defaultPhotoCheckInMonths
    }

    static func plan(
        household: Household,
        now: Date = .now,
        hour: Int = 9,
        minute: Int = 0,
        photoCheckInMonths: Int = defaultPhotoCheckInMonths,
        calendar: Calendar = .current,
        lastNudged: [String: Date] = [:],
        muted: Set<String> = []
    ) -> [PlannedNotification] {
        func at(_ day: Date) -> Date? {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        }
        var planned: [PlannedNotification] = []

        let tasks = (household.tasks ?? []).filter { !$0.isArchived && $0.isRelevant }

        // Watering: one notification per day listing every plant due, and a
        // separate one for water changes (water, LECA, sphagnum) when both fall
        // on the same day.
        struct WateringKey: Hashable { let fire: Date; let changesWater: Bool }
        var wateringByDay: [WateringKey: [String]] = [:]
        for task in tasks where task.isWatering {
            guard let due = CareSchedule.nextDue(for: task, calendar: calendar),
                  let fire = at(due), fire > now else { continue }
            let key = WateringKey(fire: fire, changesWater: task.wateringMedium != .soil)
            wateringByDay[key, default: []].append(contentsOf: task.activePlants.map(\.displayName))
        }
        for (key, names) in wateringByDay {
            let list = names.sorted().joined(separator: ", ")
            let stamp = Int(key.fire.timeIntervalSince1970)
            planned.append(PlannedNotification(
                id: key.changesWater ? "changewater-\(stamp)" : "water-\(stamp)",
                date: key.fire,
                title: key.changesWater ? "Water change day 💧" : "Watering day 💧",
                body: key.changesWater ? "Time to change the water for \(list)" : "Time to water \(list)"
            ))
        }

        for task in tasks where !task.isWatering {
            guard let due = CareSchedule.nextDue(for: task, calendar: calendar),
                  let fire = at(due), fire > now else { continue }
            planned.append(PlannedNotification(
                id: "task-\(task.uuid?.uuidString ?? "")-\(Int(fire.timeIntervalSince1970))",
                date: fire,
                title: "Plant care 🪴",
                body: taskBody(task)
            ))
        }

        for plant in (household.plants ?? []) where plant.isActive {
            if let anniversary = nextAnniversary(of: plant, after: now, hour: hour, minute: minute, calendar: calendar) {
                planned.append(anniversary)
            }
        }

        let reminders = Array(planned.sorted { $0.date < $1.date }.prefix(limit))

        // Check-ins only take the slots reminders and anniversaries leave
        // over, even when they'd fire sooner.
        let free = limit - reminders.count
        guard free > 0, photoCheckInMonths > 0 else { return reminders }
        let checkIns = photoCheckIns(for: (household.plants ?? []).filter(\.isActive), months: photoCheckInMonths,
                                     after: now, hour: hour, minute: minute, calendar: calendar,
                                     lastNudged: lastNudged, muted: muted)
        let sortedCheckIns = checkIns.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        return (reminders + sortedCheckIns.prefix(free)).sorted { $0.date < $1.date }
    }

    /// When a plant was last seen: its newest photo (by takenAt, including
    /// photos inherited from the plants it was combined from) or when it was
    /// acquired (or added), whichever is later, as a day. A new plant whose
    /// only photo is an old one from the library counts from when it arrived.
    /// `hasPhoto` says whether it has any photo at all, for the wording.
    static func lastSeen(of plant: Plant, calendar: Calendar = .current) -> (date: Date, hasPhoto: Bool)? {
        let newestPhoto = Lineage.timeline(for: plant).compactMap(\.photo.takenAt).max()
        let arrived = plant.acquiredDate ?? plant.createdAt
        guard let seen = [newestPhoto, arrived].compactMap({ $0 }).max() else { return nil }
        return (calendar.startOfDay(for: seen), newestPhoto != nil)
    }

    /// When a plant's check-ins start: `months` after it was last seen.
    static func photoCheckInStart(for plant: Plant, months: Int, calendar: Calendar) -> Date? {
        lastSeen(of: plant, calendar: calendar).flatMap { checkInStart(lastSeen: $0.date, months: months, calendar: calendar) }
    }

    private static func checkInStart(lastSeen: Date, months: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .month, value: months, to: lastSeen).map(calendar.startOfDay)
    }

    // MARK: Check-in ledger

    /// Per phone: for each plant (by id), the day of its next check-in on
    /// this phone, or the last one once that day has passed. It's what lets a
    /// reschedule keep what's already planned, and keeps a plant from being
    /// nudged again within 7 days of its last nudge whatever else changes
    /// (a photo, a new plant). Both phones plan their own, so it never syncs.
    static let lastNudgedKey = "photoCheckInLastNudged"

    static func lastNudged(in defaults: UserDefaults = .standard) -> [String: Date] {
        (defaults.dictionary(forKey: lastNudgedKey) as? [String: Double] ?? [:])
            .mapValues(Date.init(timeIntervalSince1970:))
    }

    static func saveLastNudged(_ ledger: [String: Date], in defaults: UserDefaults = .standard) {
        defaults.set(ledger.mapValues(\.timeIntervalSince1970), forKey: lastNudgedKey)
    }

    /// The ledger after a plan: each plant that has check-ins planned gets the
    /// day of its earliest one; everyone else keeps their entry (the last
    /// nudge that fired). Plants that are gone are dropped.
    static func updatedLastNudged(
        _ ledger: [String: Date],
        scheduled: [PlannedNotification],
        activePlantIDs: Set<UUID>,
        calendar: Calendar = .current
    ) -> [String: Date] {
        let active = Set(activePlantIDs.map(\.uuidString))
        var result = ledger.filter { active.contains($0.key) }
        var earliest: [String: Date] = [:]
        for item in scheduled where item.id.hasPrefix(photoCheckInPrefix) {
            guard let key = item.plantID?.uuidString else { continue }
            earliest[key] = min(earliest[key] ?? item.date, item.date)
        }
        for (key, date) in earliest { result[key] = calendar.startOfDay(for: date) }
        return result
    }

    // MARK: Muting and "this weekend"

    /// Per phone: ids of plants whose check-ins were stopped from a
    /// notification ("Stop for this plant"). Settings lists them to unmute.
    static let mutedKey = "photoCheckInMuted"

    static func mutedPlantIDs(in defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: mutedKey) ?? [])
    }

    static func setMuted(_ muted: Bool, plantID: UUID, in defaults: UserDefaults = .standard) {
        var ids = mutedPlantIDs(in: defaults)
        if muted { ids.insert(plantID.uuidString) } else { ids.remove(plantID.uuidString) }
        saveMuted(ids, in: defaults)
    }

    private static func saveMuted(_ ids: Set<String>, in defaults: UserDefaults) {
        defaults.set(ids.sorted(), forKey: mutedKey)
    }

    /// The weekend day a "Remind me this weekend" moves a check-in to: the
    /// coming Saturday at the reminder time, or Sunday when it's already
    /// Saturday past that time (then the Saturday after, once Sunday's has
    /// passed too). As a day (start of day), like the ledger.
    static func comingWeekend(after now: Date, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var day = calendar.startOfDay(for: now)
        for _ in 0..<8 {
            let weekday = calendar.component(.weekday, from: day)
            if weekday == 7 || weekday == 1,
               let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), fire > now {
                return day
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }

    /// The ledger with this plant's next check-in moved to the coming
    /// weekend. The planner keeps a ledger day that's still ahead, so that's
    /// where the next plan puts it, and the plant's weekly gap counts from there.
    static func remindingThisWeekend(
        _ ledger: [String: Date],
        plantID: UUID,
        now: Date,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> [String: Date] {
        guard let weekend = comingWeekend(after: now, hour: hour, minute: minute, calendar: calendar) else { return ledger }
        var result = ledger
        result[plantID.uuidString] = weekend
        return result
    }

    /// "Remind me this weekend" on a check-in: moves that plant's next one
    /// to the weekend and plans again. Returns once the new plan is queued.
    static func remindThisWeekend(plantID: UUID, defaults: UserDefaults = .standard, now: Date = .now) async {
        let (hour, minute) = reminderTime(in: defaults)
        saveLastNudged(remindingThisWeekend(lastNudged(in: defaults), plantID: plantID, now: now,
                                            hour: hour, minute: minute, calendar: .current), in: defaults)
        await rescheduleAndWait()
    }

    /// "Stop for this plant" on a check-in.
    static func mute(plantID: UUID, defaults: UserDefaults = .standard) async {
        setMuted(true, plantID: plantID, in: defaults)
        await rescheduleAndWait()
    }

    // MARK: Opening a tapped check-in

    /// The newest photo of the plant (or the plants it was combined from)
    /// taken on or after the day a check-in arrived: someone (usually the
    /// other phone) already answered it, so there's no need for the camera.
    static func photoAnswering(checkInOn firedAt: Date, plant: Plant, calendar: Calendar = .current) -> Photo? {
        let start = calendar.startOfDay(for: firedAt)
        return Lineage.timeline(for: plant).last { ($0.photo.takenAt ?? .distantPast) >= start }?.photo
    }

    /// The household's check-ins, planned forward from today: one on each
    /// slot day (`checkInSlotWeekdays`, so about 3 a week) for the plant
    /// that's been waiting longest, ties by plant id. A plant is waiting from
    /// its threshold day (see `photoCheckInStart`), and again 7 days after
    /// each nudge, so a backlog (30 plants with no photo for years, say) is
    /// spread over the following weeks and then comes round again, and a lone
    /// plant hears weekly.
    ///
    /// `lastNudged` is this phone's ledger (see `lastNudgedKey`). A check-in
    /// it still has ahead stays on its day, so a photo or a new plant doesn't
    /// move what's planned, and a plant is never planned within 7 days of its
    /// ledger day. `now` and the ledger are the only inputs besides the
    /// plants, so it's pure.
    static func photoCheckIns(
        for plants: [Plant],
        months: Int,
        after now: Date,
        hour: Int,
        minute: Int,
        calendar: Calendar,
        lastNudged: [String: Date] = [:],
        muted: Set<String> = []
    ) -> [PlannedNotification] {
        guard months > 0,
              let horizon = calendar.date(byAdding: .day, value: checkInWeeksAhead * 7, to: now).map(calendar.startOfDay)
        else { return [] }
        struct Waiting {
            let plant: Plant
            let key: String
            let seen: (date: Date, hasPhoto: Bool)
            var due: Date
        }
        func fireTime(on day: Date) -> Date? {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
        }
        func weekLater(_ day: Date) -> Date { calendar.date(byAdding: .day, value: 7, to: day) ?? day }

        var result: [PlannedNotification] = []
        func add(_ entry: Waiting, on day: Date, at fire: Date) {
            let gap = calendar.dateComponents([.month], from: entry.seen.date, to: day).month ?? months
            let week = (calendar.ordinality(of: .day, in: .era, for: day) ?? 0) / 7
            result.append(PlannedNotification(
                id: "\(photoCheckInPrefix)\(entry.key)-\(Int(fire.timeIntervalSince1970))",
                date: fire,
                title: photoCheckInTitle,
                body: photoCheckInBody(plantName: entry.plant.displayName, gapMonths: gap, hasPhoto: entry.seen.hasPhoto,
                                       variant: photoCheckInVariant(key: entry.key, week: week,
                                                                    count: entry.seen.hasPhoto ? photoCheckInPhrasingCount : photoCheckInNoPhotoPhrasingCount)),
                plantID: entry.plant.uuid
            ))
        }

        var waiting: [Waiting] = []
        var taken: Set<Date> = []
        for plant in plants where !muted.contains(plant.uuid?.uuidString ?? "") {
            guard let seen = lastSeen(of: plant, calendar: calendar),
                  let threshold = checkInStart(lastSeen: seen.date, months: months, calendar: calendar) else { continue }
            var entry = Waiting(plant: plant, key: plant.uuid?.uuidString ?? "", seen: seen, due: threshold)
            if let last = lastNudged[entry.key].map(calendar.startOfDay) {
                // Still ahead and still due (no newer photo since): keep it
                // where it was. Otherwise it's behind us, and a week must pass.
                if last >= threshold, let fire = fireTime(on: last), fire > now {
                    add(entry, on: last, at: fire)
                    taken.insert(last)
                }
                entry.due = max(threshold, weekLater(last))
            }
            waiting.append(entry)
        }

        var day = calendar.startOfDay(for: now)
        while day <= horizon {
            if checkInSlotWeekdays.contains(calendar.component(.weekday, from: day)), !taken.contains(day),
               let fire = fireTime(on: day), fire > now,
               let index = waiting.indices.filter({ waiting[$0].due <= day })
                   .min(by: { (waiting[$0].due, waiting[$0].key) < (waiting[$1].due, waiting[$1].key) }) {
                add(waiting[index], on: day, at: fire)
                waiting[index].due = weekLater(day)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    // MARK: Check-in wording

    /// How many phrasings the body rotates through, for plants with a photo
    /// and for plants without one.
    static let photoCheckInPhrasingCount = 4
    static let photoCheckInNoPhotoPhrasingCount = 3

    /// Which phrasing a plant gets in a given week: the same on every
    /// reschedule and on both phones (so no `hashValue`, which changes per
    /// launch), and different from one nudge to the next.
    static func photoCheckInVariant(key: String, week: Int, count: Int = photoCheckInPhrasingCount) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037  // FNV-1a
        for byte in "\(key)#\(week)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return Int(hash % UInt64(max(count, 1)))
    }

    /// "It's been 7 months since Aloe's last close-up. Show off the new growth? 📸"
    /// or, for a plant with no photo, "You've had Aloe 7 months and no close-up yet. Show it off? 📸"
    static func photoCheckInBody(plantName: String, gapMonths: Int, hasPhoto: Bool = true, variant: Int) -> String {
        let gap = gapText(months: gapMonths)
        let possessive = plantName.hasSuffix("s") ? "\(plantName)'" : "\(plantName)'s"
        let count = hasPhoto ? photoCheckInPhrasingCount : photoCheckInNoPhotoPhrasingCount
        switch (hasPhoto, ((variant % count) + count) % count) {
        case (true, 0): return "It's been \(gap) since \(possessive) last close-up. Show off the new growth? 📸"
        case (true, 1): return "\(plantName) hasn't had a photo in \(gap). How's it looking? 📸"
        case (true, 2): return "\(gap.prefix(1).uppercased() + gap.dropFirst()) since \(possessive) last portrait. Time for a fresh one? 📸"
        case (true, _): return "Say cheese, \(plantName)! The last photo was \(gap) ago. 📸"
        case (false, 0): return "You've had \(plantName) \(gap) and no close-up yet. Show it off? 📸"
        case (false, 1): return "\(plantName) has been with you \(gap) without a single photo. Time for its first? 📸"
        case (false, _): return "No photos of \(plantName) yet after \(gap). Snap one? 📸"
        }
    }

    /// "7 months", "a year", "over a year", "over 2 years".
    static func gapText(months: Int) -> String {
        if months < 12 { return months <= 1 ? "a month" : "\(months) months" }
        let years = months / 12
        if months % 12 == 0 { return years == 1 ? "a year" : "\(years) years" }
        return "over " + (years == 1 ? "a year" : "\(years) years")
    }

    /// The plant a tapped check-in should open Add photo for: the plant
    /// itself while it's active, otherwise the active plant it was combined
    /// into (following later combines too). Nil when it's gone, or was split
    /// into several so there's no one plant to pick.
    static func photoCheckInTarget(plantID: UUID, in household: Household) -> Plant? {
        var plant = (household.plants ?? []).first { $0.uuid == plantID }
        var seen: Set<NSManagedObjectID> = []
        while let current = plant, !current.isActive {
            guard seen.insert(current.objectID).inserted,
                  let event = current.consumedBy, event.kindValue == .staple,
                  let outputs = event.outputs, outputs.count == 1 else { return nil }
            plant = outputs.first
        }
        return plant
    }

    /// "Time for your quarterly hydrogen peroxide treatment: Aloe, Pothos"
    /// A one-time task just says what: "Water the cutting: Cutting"
    static func taskBody(_ task: CareTask) -> String {
        if task.unit == .once {
            let names = task.activePlants.map(\.displayName)
            let what = task.name ?? "Care task"
            return names.isEmpty ? what : "\(what): \(names.joined(separator: ", "))"
        }
        let name = lowercasedFirst(task.name ?? "care task")
        let count = Int(task.intervalCount)
        let what: String
        if let word = CareSchedule.cadenceWord(count: count, unit: task.unit) {
            what = "\(word) \(name)"
        } else {
            what = "\(name) (every \(count) \(task.unit.label(count: count)))"
        }
        let plants = task.activePlants.map(\.displayName)
        return plants.isEmpty ? "Time for your \(what)" : "Time for your \(what): \(plants.joined(separator: ", "))"
    }

    /// Lowercases a leading capital ("Hydrogen" → "hydrogen") but leaves
    /// acronyms alone ("UV lamp" stays).
    private static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        let second = text.dropFirst().first
        if second?.isUppercase == true { return text }
        return first.lowercased() + text.dropFirst()
    }

    static func nextAnniversary(
        of plant: Plant,
        after now: Date,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> PlannedNotification? {
        guard let acquired = Lineage.effectiveAcquiredDate(of: plant) else { return nil }
        let start = calendar.dateComponents([.year, .month, .day], from: acquired)
        guard let startYear = start.year, let month = start.month, let day = start.day else { return nil }
        let thisYear = calendar.component(.year, from: now)
        // First anniversary is a year after acquiring; nothing to plan if that's
        // further out than next year (e.g. an acquired date in the future).
        let firstYear = max(thisYear, startYear + 1)
        guard firstYear <= thisYear + 1 else { return nil }

        for year in firstYear...(thisYear + 1) {
            // Feb 29 falls back to Feb 28 in other years.
            var components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
            if calendar.date(from: components).map({ calendar.component(.month, from: $0) != month }) ?? true {
                components.day = day - 1
            }
            guard let fire = calendar.date(from: components), fire > now else { continue }
            let years = year - startYear
            var body = "You've had \(plant.displayName) for \(years) year\(years == 1 ? "" : "s") 🎉"
            if let event = plant.producedBy, event.kindValue == .staple, let date = event.date {
                body += " (combined \(Lineage.format(date)))"
            }
            return PlannedNotification(
                id: "\(anniversaryPrefix)\(plant.uuid?.uuidString ?? "")-\(year)",
                date: fire,
                title: "Plant anniversary",
                body: body,
                opensPlantID: plant.uuid
            )
        }
        return nil
    }

    // MARK: - Scheduling

    /// Long-press actions on a check-in. Each plant gets its own category so
    /// the buttons can name it ("Open camera for Pip").
    static let openCameraAction = "checkin.open"
    static let remindWeekendAction = "checkin.weekend"
    static let stopAction = "checkin.stop"

    static func checkInCategoryID(plantID: UUID) -> String { "photo-checkin-\(plantID.uuidString)" }

    static func checkInCategory(plantID: UUID, plantName: String) -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: checkInCategoryID(plantID: plantID),
            actions: [
                UNNotificationAction(identifier: openCameraAction, title: "Open camera for \(plantName)",
                                     options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "camera")),
                UNNotificationAction(identifier: remindWeekendAction, title: "Remind me this weekend",
                                     options: [], icon: UNNotificationActionIcon(systemImageName: "calendar")),
                UNNotificationAction(identifier: stopAction, title: "Stop for this plant",
                                     options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "bell.slash")),
            ],
            intentIdentifiers: []
        )
    }

    /// Check-ins this close get the plant's latest photo as a thumbnail.
    /// Further ones are planned again (with theirs) long before they fire, and
    /// skipping them keeps a reschedule from decoding every plant's photo.
    static let thumbnailDays = 14

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            if granted { DispatchQueue.main.async { reschedule() } }
        }
    }

    static func reminderTime(in defaults: UserDefaults = .standard) -> (hour: Int, minute: Int) {
        (defaults.object(forKey: hourKey) as? Int ?? 9, defaults.object(forKey: minuteKey) as? Int ?? 0)
    }

    /// `reschedule`, for callers that must not return before it's done (a
    /// notification action handled in the background).
    static func rescheduleAndWait(persistence: Persistence = .shared) async {
        await withCheckedContinuation { continuation in
            reschedule(persistence: persistence) { continuation.resume() }
        }
    }

    /// Replaces every pending notification with a fresh plan. `completion`
    /// runs once the requests are queued.
    ///
    /// The planning reads Core Data on the main queue. Everything slow after
    /// that (asking what's still in Notification Center, making thumbnails)
    /// runs off it. A reschedule that a newer one has overtaken stops before it
    /// touches the notification center, so the newest plan wins.
    static func reschedule(persistence: Persistence = .shared, completion: (() -> Void)? = nil) {
        let center = UNUserNotificationCenter.current()
        let context = persistence.viewContext
        let defaults = UserDefaults.standard
        let (hour, minute) = reminderTime(in: defaults)
        let checkInMonths = photoCheckInMonths(in: defaults)
        let generation = rescheduleGeneration.next()

        context.perform {
            guard let household = persistence.currentHousehold(in: context) else {
                center.removeAllPendingNotificationRequests()
                completion?()
                return
            }
            let calendar = Calendar.current
            let now = Date.now
            let active = (household.plants ?? []).filter(\.isActive)
            let activeIDs = Set(active.compactMap(\.uuid))
            // Muted plants that are gone (combined, deleted) drop off the list.
            let muted = mutedPlantIDs(in: defaults).filter { id in activeIDs.contains { $0.uuidString == id } }
            saveMuted(muted, in: defaults)
            let ledger = lastNudged(in: defaults)
            let planned = plan(household: household, now: now, hour: hour, minute: minute,
                               photoCheckInMonths: checkInMonths, calendar: calendar, lastNudged: ledger, muted: muted)
            saveLastNudged(updatedLastNudged(ledger, scheduled: planned, activePlantIDs: activeIDs, calendar: calendar),
                           in: defaults)

            // Plain values from here on, so the rest can leave the main queue.
            var names: [UUID: String] = [:]
            var latestPhotos: [UUID: NSManagedObjectID] = [:]
            let thumbnailCutoff = calendar.date(byAdding: .day, value: thumbnailDays, to: now) ?? now
            for plant in active {
                guard let id = plant.uuid else { continue }
                names[id] = plant.displayName
                if planned.contains(where: { $0.plantID == id && $0.date <= thumbnailCutoff }),
                   let photo = Lineage.timeline(for: plant).last?.photo {
                    latestPhotos[id] = photo.objectID
                }
            }

            Task.detached(priority: .utility) {
                let delivered = await center.deliveredNotifications().map { ($0.request.identifier, $0.request.content.userInfo) }
                let categoryPlants = categoryPlantIDs(planned: planned, delivered: delivered)
                let thumbnails = await CheckInThumbnails.files(for: latestPhotos, in: persistence)
                rescheduleGeneration.runIfCurrent(generation) {
                    // Only the current reschedule prunes: an overtaken one could
                    // delete a thumbnail the newer one just made.
                    CheckInThumbnails.prune(keeping: Set(thumbnails.values.map(\.lastPathComponent)), in: CheckInThumbnails.cacheFolder)
                    center.removeAllPendingNotificationRequests()
                    center.setNotificationCategories(Set(categoryPlants.compactMap { id in
                        names[id].map { checkInCategory(plantID: id, plantName: $0) }
                    }))
                    for item in planned {
                        let content = UNMutableNotificationContent()
                        content.title = item.title
                        content.body = item.body
                        content.sound = .default
                        if let plantID = item.opensPlantID {
                            content.userInfo = [plantIDKey: plantID.uuidString]
                        }
                        if let plantID = item.plantID {
                            content.userInfo = [plantIDKey: plantID.uuidString]
                            content.categoryIdentifier = checkInCategoryID(plantID: plantID)
                            if item.date <= thumbnailCutoff, let file = thumbnails[plantID],
                               let attachment = CheckInThumbnails.attachment(copying: file, id: item.id) {
                                content.attachments = [attachment]
                            }
                        }
                        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
                        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                        center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
                    }
                }
                completion?()
            }
        }
    }

    /// The plants whose check-in actions have to stay registered: every plant
    /// in the plan, plus every plant with a check-in still sitting in
    /// Notification Center. Categories are replaced as a whole, so leaving a
    /// delivered check-in's plant out strips the buttons off it.
    static func categoryPlantIDs(planned: [PlannedNotification], delivered: [(identifier: String, userInfo: [AnyHashable: Any])]) -> Set<UUID> {
        var ids = Set(planned.compactMap(\.plantID))
        for item in delivered where item.identifier.hasPrefix(photoCheckInPrefix) {
            if let raw = item.userInfo[plantIDKey] as? String, let id = UUID(uuidString: raw) { ids.insert(id) }
        }
        return ids
    }
}

/// Numbers the reschedules, so one that was overtaken can tell.
final class RescheduleGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0

    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        current += 1
        return current
    }

    /// Runs `work` only if no newer reschedule has started since `generation`.
    func runIfCurrent(_ generation: Int, _ work: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if generation == current { work() }
    }
}

private let rescheduleGeneration = RescheduleGeneration()

/// The latest-photo thumbnails attached to check-ins. Each is made once and
/// kept in the caches folder (one small JPEG per photo), so a launch only
/// copies files instead of decoding and re-encoding every plant's photo.
enum CheckInThumbnails {
    static let maxPixel: CGFloat = 300

    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("checkin-thumbnails", isDirectory: true)
    }

    /// The cached thumbnail for each plant's photo, made now if it isn't there
    /// yet. Runs on a background context. It never deletes anything: the
    /// caller prunes (see `prune`) once it knows its plan is still current.
    static func files(for photos: [UUID: NSManagedObjectID], in persistence: Persistence, folder: URL = cacheFolder) async -> [UUID: URL] {
        guard !photos.isEmpty else { return [:] }
        let context = persistence.container.newBackgroundContext()
        return await context.perform {
            var result: [UUID: URL] = [:]
            for (plantID, objectID) in photos {
                guard let photo = try? context.existingObject(with: objectID) as? Photo,
                      let uuid = photo.uuid, let data = photo.imageData,
                      let url = file(photoID: uuid, imageData: data, in: folder) else { continue }
                result[plantID] = url
            }
            return result
        }
    }

    /// The thumbnail file for one photo: `<photo id>-<byte count>.jpg`, so a
    /// photo that's edited (a crop changes its bytes) gets a new file.
    static func file(photoID: UUID, imageData: Data, in folder: URL) -> URL? {
        let manager = FileManager.default
        let url = folder.appendingPathComponent("\(photoID.uuidString)-\(imageData.count).jpg")
        if manager.fileExists(atPath: url.path) { return url }
        guard let image = ImageTools.thumbnail(from: imageData, maxPixel: maxPixel),
              let jpeg = image.jpegData(compressionQuality: 0.8) else { return nil }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // The photo's older thumbnails (before an edit) are dead now.
        for old in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix(photoID.uuidString) {
            try? manager.removeItem(at: folder.appendingPathComponent(old))
        }
        guard (try? jpeg.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    static func prune(keeping names: Set<String>, in folder: URL) {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// iOS moves an attachment's file into its own store, so each request
    /// gets a copy and the cached thumbnail stays put.
    static func attachment(copying file: URL, id: String) -> UNNotificationAttachment? {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("checkin-attachments", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("\(id).jpg")
        try? manager.removeItem(at: copy)
        guard (try? manager.copyItem(at: file, to: copy)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "thumbnail", url: copy, options: nil)
    }
}

/// A tapped check-in on its way to the camera. If it can't be shown within
/// `lifetime` (another sheet stayed up, the app was in the background), it's
/// dropped, so the camera never pops up later on its own.
struct PhotoCheckInRequest: Equatable {
    static let lifetime: TimeInterval = 60

    let plantID: UUID
    /// When the notification arrived; a photo since that day means someone
    /// already checked in. Nil when it wasn't from a notification.
    let firedAt: Date?
    let requestedAt: Date

    func isExpired(at now: Date) -> Bool {
        now.timeIntervalSince(requestedAt) > Self.lifetime
    }
}

/// Rebuilds notifications when the other phone's changes sync in. Imports can
/// arrive in bursts, so it waits for a quiet second first.
final class RemoteChangeObserver {
    static let shared = RemoteChangeObserver()
    private var pending: DispatchWorkItem?
    private var token: NSObjectProtocol?

    func start(persistence: Persistence = .shared) {
        guard token == nil else { return }
        token = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange,
            object: persistence.container.persistentStoreCoordinator,
            queue: .main
        ) { [weak self] _ in
            self?.pending?.cancel()
            let work = DispatchWorkItem { NotificationPlanner.reschedule(persistence: persistence) }
            self?.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
    }
}

/// Rebuilds notifications when a photo is added, deleted or redated on this
/// phone, so a plant's check-ins stop as soon as it has a newer photo. (The
/// other phone's photos arrive through `RemoteChangeObserver`.)
final class PhotoChangeObserver {
    static let shared = PhotoChangeObserver()
    private var token: NSObjectProtocol?

    func start(persistence: Persistence = .shared) {
        guard token == nil else { return }
        token = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave,
            object: persistence.viewContext,
            queue: .main
        ) { note in
            let keys = [NSInsertedObjectsKey, NSDeletedObjectsKey, NSUpdatedObjectsKey]
            let touchedPhoto = keys.contains { key in
                (note.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is Photo } ?? false
            }
            if touchedPhoto { NotificationPlanner.reschedule(persistence: persistence) }
        }
    }
}
