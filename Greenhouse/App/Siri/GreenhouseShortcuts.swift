import AppIntents
import CoreData

/// Siri phrases that work the moment the app is installed, no Shortcuts setup.
/// Every phrase has to name the app ("…in Greenhouse"): that's how Siri knows
/// which app to ask. A phrase with \(\.$plant) is spelled out once per plant
/// from `PlantQuery.suggestedEntities()`, so the list is refreshed whenever
/// plants change (`SiriPlantNames`).
struct GreenhouseShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .lime

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WhenToWaterIntent(),
            phrases: [
                "When do I water \(\.$plant) in \(.applicationName)",
                "When do I water my \(\.$plant) in \(.applicationName)",
                "When do I water the \(\.$plant) in \(.applicationName)",
                "When do I need to water \(\.$plant) in \(.applicationName)",
                "When do I need to water my \(\.$plant) in \(.applicationName)",
                "When do I need to water the \(\.$plant) in \(.applicationName)",
                "When does \(\.$plant) need water in \(.applicationName)",
                "\(.applicationName) when do I water \(\.$plant)",
                "Ask \(.applicationName) when to water \(\.$plant)",
                "When do I water my plant in \(.applicationName)",
            ],
            shortTitle: "When to Water",
            systemImageName: "drop"
        )
        AppShortcut(
            intent: MarkWateredIntent(),
            phrases: [
                "Mark \(\.$plant) as watered in \(.applicationName)",
                "Mark my \(\.$plant) as watered in \(.applicationName)",
                "Mark the \(\.$plant) as watered in \(.applicationName)",
                "I watered \(\.$plant) in \(.applicationName)",
                "I watered my \(\.$plant) in \(.applicationName)",
                "I watered the \(\.$plant) in \(.applicationName)",
                "\(.applicationName) I watered \(\.$plant)",
                "Mark a plant as watered in \(.applicationName)",
            ],
            shortTitle: "Mark Watered",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: WhatNeedsWaterIntent(),
            phrases: [
                "What needs water in \(.applicationName)",
                "What needs water today in \(.applicationName)",
                "Which plants need water in \(.applicationName)",
                "Ask \(.applicationName) what needs water",
            ],
            shortTitle: "Needs Water Today",
            systemImageName: "drop.triangle"
        )
    }
}

/// Tells Siri the plant names again when a plant is added, renamed or
/// retired, here or on the other phone. Batched, because a sync can touch
/// many plants at once.
final class SiriPlantNames {
    static let shared = SiriPlantNames()
    private var tokens: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?

    func start(persistence: Persistence = .shared) {
        guard tokens.isEmpty else { return }
        // Saves on this phone, and the other phone's changes as they merge in.
        let names: [Notification.Name] = [.NSManagedObjectContextDidSave, .NSManagedObjectContextObjectsDidChange]
        tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: persistence.viewContext, queue: .main) { [weak self] note in
                guard Self.touchesPlantNames(note) else { return }
                self?.refreshSoon()
            }
        }
        refreshSoon()
    }

    private static let nameKeys: Set<String> = ["nickname", "commonName", "scientificName", "status", "location"]

    private static func touchesPlantNames(_ note: Notification) -> Bool {
        let info = note.userInfo ?? [:]
        for key in [NSInsertedObjectsKey, NSDeletedObjectsKey] {
            if (info[key] as? Set<NSManagedObject>)?.contains(where: { $0 is Plant }) == true { return true }
        }
        let updated = (info[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? [])
            .union(info[NSRefreshedObjectsKey] as? Set<NSManagedObject> ?? [])
        // A merged change has no changedValues left, so any refreshed plant counts.
        return updated.contains { object in
            guard object is Plant else { return false }
            let changed = Set(object.changedValuesForCurrentEvent().keys)
            return changed.isEmpty || !changed.isDisjoint(with: nameKeys)
        }
    }

    private func refreshSoon() {
        pending?.cancel()
        let work = DispatchWorkItem { GreenhouseShortcuts.updateAppShortcutParameters() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
}
