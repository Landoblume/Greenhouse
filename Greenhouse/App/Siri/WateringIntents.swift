import AppIntents
import SwiftUI

/// "When do I water the Hoya in Greenhouse?"
struct WhenToWaterIntent: AppIntent {
    static var title: LocalizedStringResource = "When to Water"
    static var description = IntentDescription("Hear when a plant needs water next.")

    @Parameter(title: "Plant", requestValueDialog: "Which plant?")
    var plant: PlantEntity

    static var parameterSummary: some ParameterSummary { Summary("When to water \(\.$plant)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        guard let found = PlantLookup.plant(id: plant.id) else {
            return .result(dialog: "\(SiriIntentText.missing)", view: WaterSnippet(card: nil))
        }
        let answer = SiriAnswers.whenToWater(found, viewer: SiriIntentText.myName)
        return .result(dialog: "\(answer)", view: WaterSnippet(card: .init(found)))
    }
}

/// "Mark the Hoya as watered in Greenhouse."
struct MarkWateredIntent: AppIntent {
    static var title: LocalizedStringResource = "Mark as Watered"
    static var description = IntentDescription("Log that a plant was watered, like tapping Done on the Care tab.")

    @Parameter(title: "Plant", requestValueDialog: "Which plant did you water?")
    var plant: PlantEntity

    static var parameterSummary: some ParameterSummary { Summary("Mark \(\.$plant) as watered") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let persistence = Persistence.shared
        guard let found = PlantLookup.plant(id: plant.id), let household = found.household ?? PlantLookup.household else {
            return .result(dialog: "\(SiriIntentText.missing)", view: WaterSnippet(card: nil))
        }
        let outcome = SiriAnswers.markWatered(found, by: SiriIntentText.myName ?? "", household: household,
                                              context: persistence.viewContext, persistence: persistence)
        if let log = outcome.log {
            persistence.save(persistence.viewContext)
            // Lets the Care tab's Done circle take it back today, same as a tap.
            CareUndoMemory.shared.remember(log)
            await NotificationPlanner.rescheduleAndWait(persistence: persistence)
        }
        return .result(dialog: "\(outcome.dialog)", view: WaterSnippet(card: .init(found)))
    }
}

/// "What needs water in Greenhouse?"
struct WhatNeedsWaterIntent: AppIntent {
    static var title: LocalizedStringResource = "What Needs Water"
    static var description = IntentDescription("Hear which plants need water today.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let household = PlantLookup.household else { return .result(dialog: "\(SiriIntentText.noHousehold)") }
        return .result(dialog: "\(SiriAnswers.needsWaterToday(in: household))")
    }
}

enum SiriIntentText {
    static let missing = "I couldn't find that plant in Greenhouse."
    static let noHousehold = "Open Greenhouse once to set up your plants first."

    /// This phone's name from Settings, so logs read "Watered by Sam" and Siri says "You".
    static var myName: String? {
        let name = UserDefaults.standard.string(forKey: SettingsKey.myName)?.trimmingCharacters(in: .whitespaces)
        return name?.isEmpty == false ? name : nil
    }
}

/// The small card under Siri's answer: name, what's due, how often.
struct WaterSnippet: View {
    struct Card {
        let name: String
        let verb: String
        let status: DueStatus?
        let cadence: String?
        let icon: String

        @MainActor
        init(_ plant: Plant) {
            name = plant.displayName
            verb = plant.mediumValue.careTaskName
            icon = plant.mediumValue.careIcon
            let task = plant.wateringTask
            status = task.flatMap { CareSchedule.status(of: $0) }
            cadence = task.map { CareSchedule.cadence(count: Int($0.intervalCount), unit: $0.unit).capitalizedFirst }
        }
    }

    let card: Card?

    var body: some View {
        if let card {
            HStack(spacing: GH.Space.s) {
                Image(systemName: card.icon)
                    .font(.title2)
                    .foregroundStyle(tint(card))
                    .frame(width: 44, height: 44)
                    .background(tint(card).opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.name).font(.headline)
                    Text(card.status.map { "\(card.verb) · \($0.label)" } ?? "No watering schedule")
                        .font(.subheadline)
                        .foregroundStyle(card.status?.needsAttention == true ? GH.Palette.terraInk : GH.Palette.ink2)
                    if let cadence = card.cadence {
                        Text(cadence).font(.caption).foregroundStyle(GH.Palette.ink2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(GH.Space.m)
        }
    }

    private func tint(_ card: Card) -> Color {
        card.status?.needsAttention == true ? GH.Palette.terra : GH.Palette.sky
    }
}
