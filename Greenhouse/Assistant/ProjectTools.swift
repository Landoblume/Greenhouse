import CoreData

/// The assistant's project write tool: `create_project`. Proposes a draft
/// card and creates the project through Plans, like the Plans tab does.
enum ProjectTools {
    static let handlers: [WriteToolHandler] = [createProject]

    /// Most steps or supplies one project can carry from the assistant.
    static let maxItems = 40

    private struct Supply {
        let name: String
        let cost: Double
    }

    /// `create_project { title, plant_refs, steps, supplies: [{name, cost}], budget, notes? }`:
    /// one card row showing everything the project would start with. Over
    /// budget gets a warning on the row, before anything is saved.
    static let createProject = WriteToolHandler(name: "create_project", proposing: { input, refs, toolContext in
        let title = try input.requiredString("title")
        let notes = input.optionalString("notes")
        let budget = try input.requiredNumber("budget")
        let steps = try input.requiredStringArray("steps", allowEmpty: true)
        let supplies = try readSupplies(input)
        guard steps.count <= maxItems, supplies.count <= maxItems else {
            throw ToolInputError("A project can have at most \(maxItems) steps and \(maxItems) supplies.")
        }

        // Same plant named twice counts once.
        var plants: [Plant] = []
        for ref in try input.requiredStringArray("plant_refs", allowEmpty: true) {
            let plant = try refs.requirePlant(ref, in: toolContext.context)
            if !plants.contains(plant) { plants.append(plant) }
        }

        let total = supplies.reduce(0) { $0 + $1.cost }
        var warning: String?
        // Whole cents, so 1.10 + 2.20 against a 3.30 budget isn't "over" by float noise.
        if budget > 0, (total * 100).rounded() > (budget * 100).rounded() {
            warning = "Supplies come to \(ProjectSummary.money(total)), over the \(ProjectSummary.money(budget)) budget."
        }

        // Keep ids, not objects: the plants are looked up again when the user
        // taps Do it, and any deleted since (say, on the other phone) are dropped.
        let plantIDs = plants.map(\.objectID)
        func livePlants(_ context: ToolContext) -> [Plant] {
            plantIDs.compactMap { id in
                guard let plant = try? context.context.existingObject(with: id) as? Plant, !plant.isDeleted else { return nil }
                return plant
            }
        }

        let change = ProposedChange(
            title: "New project: \(title)",
            detail: detail(plants: plants, steps: steps, supplies: supplies, total: total, budget: budget, notes: notes),
            kind: .project,
            warning: warning,
            // No precheck: a project with fewer plants (or none) is still worth making.
            apply: { context in
                let kept = livePlants(context)
                let project = Plans.addProject(title: title, notes: notes, targetDate: nil, plants: kept, collection: nil,
                                               household: context.household, context: context.context,
                                               persistence: context.persistence)
                Plans.updateDetails(project, budget: budget, place: nil, link: nil)
                for step in steps {
                    Plans.addItem(.step, title: step, to: project, household: context.household,
                                  context: context.context, persistence: context.persistence)
                }
                for supply in supplies {
                    Plans.addItem(.supply, title: supply.name, cost: supply.cost, to: project, household: context.household,
                                  context: context.context, persistence: context.persistence)
                }
                var result = "applied: created project \"\(title)\" with \(steps.count) steps and \(supplies.count) supplies."
                let gone = plantIDs.count - kept.count
                if gone > 0 { result += " \(gone) of the plants no longer exist, so they were left out." }
                return result
            }
        )
        return [change]
    })

    private static func readSupplies(_ input: JSONValue) throws -> [Supply] {
        guard let items = input["supplies"]?.array else {
            throw ToolInputError("supplies must be a list of {name, cost} objects.")
        }
        return try items.map { item in
            guard let name = item.optionalString("name"), let cost = item["cost"]?.double, cost.isFinite, cost >= 0 else {
                throw ToolInputError("Each supply needs a name and a cost of 0 or more.")
            }
            return Supply(name: name, cost: cost)
        }
    }

    /// The card row's second line: plants, steps, supplies with costs, budget.
    private static func detail(plants: [Plant], steps: [String], supplies: [Supply], total: Double,
                               budget: Double, notes: String?) -> String {
        var lines: [String] = []
        lines.append(plants.isEmpty ? "Plants: none" : "Plants: " + plants.map(\.displayName).joined(separator: ", "))
        if steps.isEmpty {
            lines.append("Steps: none")
        } else {
            lines.append("Steps:")
            lines += steps.enumerated().map { "\($0 + 1). \($1)" }
        }
        if supplies.isEmpty {
            lines.append("Supplies: none")
        } else {
            lines.append("Supplies:")
            lines += supplies.map { "\($0.name): \(ProjectSummary.money($0.cost))" }
            lines.append("Supplies total: \(ProjectSummary.money(total))")
        }
        lines.append("Budget: " + (budget > 0 ? ProjectSummary.money(budget) : "none set"))
        if let notes { lines.append("Notes: \(notes)") }
        return lines.joined(separator: "\n")
    }
}
