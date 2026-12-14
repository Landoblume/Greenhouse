import CoreData

/// What a tool works against: the live household on the main context, and the
/// moment it runs. Built fresh at each step (proposing, then again when the
/// user taps Do it), so a precheck sees the data as it is now.
struct ToolContext {
    let household: Household
    let context: NSManagedObjectContext
    let persistence: Persistence
    let now: Date
    let calendar: Calendar
    /// This phone's name (Settings), for care logs; empty when unset.
    let myName: String
}

// MARK: - Write tools

/// What a proposed change does, so its confirm-card row can look the part
/// (its own symbol and color). `.generic` is the default for call sites that
/// don't say.
enum ChangeKind: Equatable {
    case generic, done, snooze, interval, add, delete, project, note
}

/// One change a write tool proposes: a row on the confirm card. Nothing
/// happens until the user taps Do it / Apply all; then `precheck` runs
/// against live data and, if it has no objection, `apply`.
struct ProposedChange: Identifiable {
    let id = UUID()
    /// The row's main line ("Water Fern: mark done").
    var title: String
    /// A second, quieter line.
    var detail: String?
    /// Drawn red (deleting something).
    var destructive: Bool = false
    /// Picks the row's symbol and color on the confirm card. Looks only.
    var kind: ChangeKind = .generic
    /// A heads-up shown under the row ("Supplies come to $80, over the $50 budget").
    var warning: String?
    /// Why this row should be skipped now (say, someone already did it
    /// today on the other phone), or nil to go ahead.
    var precheck: (ToolContext) -> String? = { _ in nil }
    /// Makes the change through the app's domain code and returns the tool
    /// result text for the model ("applied", or a short note). The session
    /// saves and reschedules notifications afterwards.
    var apply: (ToolContext) -> String
}

/// A write tool: turns the model's input into proposed changes. Returning a
/// `ToolInputError` sends the model an error result instead of a card.
struct WriteToolHandler {
    let name: String
    let propose: (_ input: JSONValue, _ refs: RefTable, _ context: ToolContext) -> Result<[ProposedChange], ToolInputError>

    init(name: String, propose: @escaping (_ input: JSONValue, _ refs: RefTable, _ context: ToolContext) -> Result<[ProposedChange], ToolInputError>) {
        self.name = name
        self.propose = propose
    }

    /// For handlers written with `try`: a thrown `ToolInputError` (the
    /// `JSONValue.required…` readers and `RefTable.require…` throw one) becomes
    /// the error result.
    init(name: String, proposing body: @escaping (_ input: JSONValue, _ refs: RefTable, _ context: ToolContext) throws -> [ProposedChange]) {
        self.init(name: name) { input, refs, context in
            do {
                return .success(try body(input, refs, context))
            } catch let error as ToolInputError {
                return .failure(error)
            } catch {
                return .failure(ToolInputError("\(error)"))
            }
        }
    }
}

// MARK: - Read tools

/// A tool that only reads, run as soon as the model asks.
struct ReadToolHandler {
    let name: String
    let run: (_ input: JSONValue, _ refs: RefTable, _ context: ToolContext) -> Result<String, ToolInputError>
}

enum ReadTools {
    static let handlers: [ReadToolHandler] = [careHistory]

    /// How many past entries per task `care_history` returns.
    static let historyLimit = 10

    /// `care_history { plant_ref }`: each of the plant's tasks with its recent
    /// done dates, the gaps between them in days, and who (you/partner).
    static let careHistory = ReadToolHandler(name: "care_history") { input, refs, context in
        let plant: Plant
        do {
            plant = try refs.requirePlant(try input.requiredString("plant_ref"), in: context.context)
        } catch let error as ToolInputError {
            return .failure(error)
        } catch {
            return .failure(ToolInputError("\(error)"))
        }
        let calendar = context.calendar
        let tasks: [JSONValue] = plant.activeTasks.map { task in
            let logs = (task.logs ?? []).compactMap { log -> (Date, String?)? in
                guard let doneAt = log.doneAt else { return nil }
                return (doneAt, AssistantSnapshot.who(log.doneBy, myName: context.myName))
            }
            .sorted { $0.0 > $1.0 }
            .prefix(historyLimit + 1)
            var entries: [JSONValue] = []
            let list = Array(logs)
            for (index, entry) in list.prefix(historyLimit).enumerated() {
                var item: [String: JSONValue] = ["date": .string(AssistantSnapshot.dayString(entry.0, calendar: calendar))]
                if let by = entry.1 { item["by"] = .string(by) }
                if index + 1 < list.count {
                    let older = calendar.startOfDay(for: list[index + 1].0)
                    let gap = calendar.dateComponents([.day], from: older, to: calendar.startOfDay(for: entry.0)).day ?? 0
                    item["days_since_previous"] = .int(gap)
                }
                entries.append(.object(item))
            }
            return .object([
                "ref": .string(refs.ref(for: task)),
                "name": .string(task.isWatering ? (task.name ?? task.wateringMedium.careTaskName) : task.title),
                "every": .string(task.unit == .once ? "once" : "\(task.intervalCount) \(task.unit.rawValue)"),
                "recent": .array(entries),
            ])
        }
        let result: JSONValue = [
            "plant_ref": .string(refs.ref(for: plant)),
            "today": .string(AssistantSnapshot.dayString(context.now, calendar: calendar)),
            "tasks": .array(tasks),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(result)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return .success(text)
    }
}
