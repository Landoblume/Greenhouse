import CoreData

/// Short refs the assistant uses for plants (`p1`), care tasks (`t1`) and
/// projects (`j1`), so the snapshot stays small and carries no ids.
///
/// Stable for the whole conversation: an object keeps its ref even as the
/// household changes, and new objects get the next number. A ref resolves to
/// the live object at the moment it's used; one that isn't known, or whose
/// object is gone, resolves to nil (a tool error result, never a crash).
final class RefTable {
    enum Kind: String, CaseIterable {
        case plant = "p", task = "t", project = "j"

        var entityName: String {
            switch self {
            case .plant: "Plant"
            case .task: "CareTask"
            case .project: "Project"
            }
        }

        var noun: String {
            switch self {
            case .plant: "plant"
            case .task: "care task"
            case .project: "project"
            }
        }
    }

    /// uuid, or the object id's URI for an object that has none.
    private enum Key: Hashable {
        case uuid(UUID)
        case uri(URL)
    }

    private var refs: [Kind: [Key: String]] = [:]
    private var keys: [String: Key] = [:]
    private var counters: [Kind: Int] = [:]

    // MARK: Assigning

    func ref(for plant: Plant) -> String { ref(.plant, key(plant.uuid, plant)) }
    func ref(for task: CareTask) -> String { ref(.task, key(task.uuid, task)) }
    func ref(for project: Project) -> String { ref(.project, key(project.uuid, project)) }

    private func key(_ uuid: UUID?, _ object: NSManagedObject) -> Key {
        uuid.map(Key.uuid) ?? .uri(object.objectID.uriRepresentation())
    }

    private func ref(_ kind: Kind, _ key: Key) -> String {
        if let existing = refs[kind]?[key] { return existing }
        let next = (counters[kind] ?? 0) + 1
        counters[kind] = next
        let ref = "\(kind.rawValue)\(next)"
        refs[kind, default: [:]][key] = ref
        keys[ref] = key
        return ref
    }

    // MARK: Resolving

    func plant(_ ref: String, in context: NSManagedObjectContext) -> Plant? { resolve(ref, .plant, in: context) }
    func task(_ ref: String, in context: NSManagedObjectContext) -> CareTask? { resolve(ref, .task, in: context) }
    func project(_ ref: String, in context: NSManagedObjectContext) -> Project? { resolve(ref, .project, in: context) }

    /// The live plant for `ref`, or a `ToolInputError` naming the bad ref.
    func requirePlant(_ ref: String, in context: NSManagedObjectContext) throws -> Plant {
        guard let plant = plant(ref, in: context) else { throw Self.unknown(ref, .plant) }
        return plant
    }

    func requireTask(_ ref: String, in context: NSManagedObjectContext) throws -> CareTask {
        guard let task = task(ref, in: context) else { throw Self.unknown(ref, .task) }
        return task
    }

    func requireProject(_ ref: String, in context: NSManagedObjectContext) throws -> Project {
        guard let project = project(ref, in: context) else { throw Self.unknown(ref, .project) }
        return project
    }

    static func unknown(_ ref: String, _ kind: Kind) -> ToolInputError {
        ToolInputError("Unknown \(kind.noun) ref \"\(ref)\". Use a \(kind.rawValue)-ref from the snapshot.")
    }

    private func resolve<T: NSManagedObject>(_ ref: String, _ kind: Kind, in context: NSManagedObjectContext) -> T? {
        let trimmed = ref.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(kind.rawValue), let key = keys[trimmed] else { return nil }
        let object: NSManagedObject?
        switch key {
        case .uuid(let uuid):
            let request = NSFetchRequest<NSManagedObject>(entityName: kind.entityName)
            request.predicate = NSPredicate(format: "uuid == %@", uuid as CVarArg)
            request.fetchLimit = 1
            object = (try? context.fetch(request))?.first
        case .uri(let url):
            object = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: url)
                .flatMap { try? context.existingObject(with: $0) }
        }
        guard let object = object as? T, !object.isDeleted else { return nil }
        return object
    }
}
