import AppIntents
import CoreData

/// A plant as Siri and Shortcuts see it. Only a snapshot: intents look the
/// real Plant up again by uuid before reading or changing anything.
struct PlantEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Plant"
    static var defaultQuery = PlantQuery()

    let id: UUID
    let name: String
    let subtitle: String?
    /// Other names Siri should accept: the species' common names and its Latin name,
    /// so "the Hoya" finds a plant called "Wax plant".
    let synonyms: [String]

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: subtitle.map { "\($0)" },
            image: DisplayRepresentation.Image(systemName: "leaf.fill"),
            synonyms: synonyms.map { "\($0)" }
        )
    }

    init?(_ plant: Plant) {
        guard let uuid = plant.uuid else { return nil }
        id = uuid
        name = plant.displayName
        // Tells two plants with the same name apart when Siri asks "Which one?"
        let location = plant.location?.trimmingCharacters(in: .whitespaces)
        subtitle = (location?.isEmpty == false ? location : nil) ?? plant.scientificName
        var names = [plant.nickname, plant.commonName, plant.scientificName].compactMap { $0 }
        names += plant.species?.common ?? []
        synonyms = PlantLookup.unique(names.filter { $0.caseInsensitiveCompare(plant.displayName) != .orderedSame })
    }
}

struct PlantQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlantEntity] {
        identifiers.compactMap { PlantLookup.plant(id: $0).flatMap(PlantEntity.init) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlantEntity] {
        PlantLookup.plants(matching: string).compactMap(PlantEntity.init)
    }

    /// Every plant on the home screen. This is also the list App Shortcuts
    /// turns into ready-made phrases ("When do I water Holly in Greenhouse").
    @MainActor
    func suggestedEntities() async throws -> [PlantEntity] {
        PlantLookup.activePlants().compactMap(PlantEntity.init)
    }
}

/// Finds plants in this phone's household for Siri.
@MainActor
enum PlantLookup {
    static var context: NSManagedObjectContext { Persistence.shared.viewContext }

    static var household: Household? { Persistence.shared.currentHousehold(in: context) }

    static func activePlants() -> [Plant] {
        (household?.plants ?? []).filter(\.isActive).sorted {
            if $0.displayName != $1.displayName { return $0.displayName < $1.displayName }
            return ($0.uuid?.uuidString ?? "") < ($1.uuid?.uuidString ?? "")
        }
    }

    static func plant(id: UUID) -> Plant? {
        activePlants().first { $0.uuid == id }
    }

    /// Any of its names contains what was said, or what was said contains one
    /// of its names ("the hoya on the shelf"). Case and accents don't matter.
    static func plants(matching spoken: String) -> [Plant] {
        let query = normalized(spoken).replacingOccurrences(of: #"^(the|my) "#, with: "", options: .regularExpression)
        guard !query.isEmpty else { return [] }
        return activePlants().filter { plant in
            names(of: plant).map(normalized).contains { name in
                !name.isEmpty && (name.contains(query) || query.contains(name))
            }
        }
    }

    static func names(of plant: Plant) -> [String] {
        [plant.nickname, plant.commonName, plant.scientificName].compactMap { $0 } + (plant.species?.common ?? [])
    }

    nonisolated static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert(normalized($0)).inserted }
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
