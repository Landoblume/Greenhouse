import CoreData
import XCTest
@testable import Greenhouse

/// create_project: one confirm-card row, an over-budget warning, and Do it
/// creating a project the Plans tab lists with its steps and supplies.
final class AssistantProjectToolsTests: XCTestCase {
    private let now = day(2026, 12, 13)

    private func toolContext(_ store: TestStore) -> ToolContext {
        ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                    now: now, calendar: .current, myName: "")
    }

    private func input(plants: [JSONValue] = [], budget: Double = 50, supplies: [JSONValue]? = nil) -> JSONValue {
        [
            "title": "  Repot the fern shelf ",
            "plant_refs": .array(plants),
            "steps": ["Soak the roots", "Pot up", "Water in"],
            "supplies": .array(supplies ?? [
                ["name": "Terracotta pot", "cost": 18.5],
                ["name": "Potting mix", "cost": 12],
            ]),
            "budget": .double(budget),
            "notes": "Do it on the weekend",
        ]
    }

    func testCardShowsEverythingAndStaysUnderBudget() throws {
        let store = TestStore()
        let fern = store.plant(nickname: "Fernie", acquired: day(2026, 11, 1))
        let refs = RefTable()
        let ref = refs.ref(for: fern)

        let changes = try ProjectTools.createProject.propose(input(plants: [.string(ref), .string(ref)]), refs, toolContext(store)).get()

        XCTAssertEqual(changes.count, 1, "one card row")
        let row = changes[0]
        XCTAssertEqual(row.kind, .project)
        XCTAssertEqual(row.title, "New project: Repot the fern shelf")
        let detail = try XCTUnwrap(row.detail)
        for expected in ["Fernie", "1. Soak the roots", "3. Water in", "Terracotta pot: \(ProjectSummary.money(18.5))",
                         "Potting mix: \(ProjectSummary.money(12))", "Budget: \(ProjectSummary.money(50))", "Do it on the weekend"] {
            XCTAssertTrue(detail.contains(expected), "\(expected) missing from: \(detail)")
        }
        XCTAssertEqual(detail.components(separatedBy: "Fernie").count - 1, 1, "a repeated plant ref counts once")
        XCTAssertNil(row.warning, "30.50 is under the 50 budget")
        XCTAssertFalse(row.destructive)
    }

    func testOverBudgetWarns() throws {
        let store = TestStore()
        let changes = try ProjectTools.createProject.propose(input(budget: 20), RefTable(), toolContext(store)).get()
        let warning = try XCTUnwrap(changes[0].warning)
        XCTAssertTrue(warning.contains(ProjectSummary.money(30.5)), warning)
        XCTAssertTrue(warning.contains(ProjectSummary.money(20)), warning)

        let exact = try ProjectTools.createProject.propose(input(budget: 30.5), RefTable(), toolContext(store)).get()
        XCTAssertNil(exact[0].warning, "exactly on budget isn't over")
        let unset = try ProjectTools.createProject.propose(input(budget: 0), RefTable(), toolContext(store)).get()
        XCTAssertNil(unset[0].warning, "no budget set, nothing to be over")
    }

    func testFloatNoiseIsNotOverBudget() throws {
        let store = TestStore()
        let supplies: [JSONValue] = [["name": "Pot", "cost": 1.1], ["name": "Mix", "cost": 2.2]]
        let changes = try ProjectTools.createProject.propose(input(budget: 3.3, supplies: supplies), RefTable(), toolContext(store)).get()
        XCTAssertNil(changes[0].warning, "1.1 + 2.2 is 3.30 in cents, not over a 3.30 budget")

        let over = try ProjectTools.createProject.propose(input(budget: 3.29, supplies: supplies), RefTable(), toolContext(store)).get()
        XCTAssertNotNil(over[0].warning, "a cent over still warns")
    }

    func testProposingSavesNothingAndDoItCreatesTheProject() throws {
        let store = TestStore()
        let fern = store.plant(nickname: "Fernie", acquired: day(2026, 11, 1))
        let moss = store.plant(nickname: "Mossy", acquired: day(2026, 11, 1))
        let refs = RefTable()
        let plants: [JSONValue] = [.string(refs.ref(for: fern)), .string(refs.ref(for: moss))]

        let row = try ProjectTools.createProject.propose(input(plants: plants), refs, toolContext(store)).get()[0]
        XCTAssertEqual(Plans.open(store.household.projects ?? []).count, 0, "nothing exists before Do it")

        XCTAssertNil(row.precheck(toolContext(store)))
        XCTAssertTrue(row.apply(toolContext(store)).hasPrefix("applied"))
        store.save()

        let project = try XCTUnwrap(Plans.open(store.household.projects ?? []).first)
        XCTAssertEqual(project.title, "Repot the fern shelf")
        XCTAssertEqual(project.notes, "Do it on the weekend")
        XCTAssertEqual(project.budget, 50)
        XCTAssertEqual(Set((project.plants ?? []).map(\.displayName)), ["Fernie", "Mossy"])
        XCTAssertEqual(Plans.items(.step, of: project).map(\.title), ["Soak the roots", "Pot up", "Water in"])
        XCTAssertEqual(Plans.items(.supply, of: project).map(\.title), ["Terracotta pot", "Potting mix"])
        XCTAssertEqual(Plans.items(.supply, of: project).map(\.cost), [18.5, 12])
        XCTAssertEqual(Plans.estimatedCost(of: project), 30.5)
        XCTAssertEqual(Plans.state(of: project), .planned)
        XCTAssertTrue((fern.projects ?? []).contains(project), "shows on the plant's page too")
    }

    func testPlantDeletedBeforeDoItIsLeftOut() throws {
        let store = TestStore()
        let fern = store.plant(nickname: "Fernie", acquired: day(2026, 11, 1))
        let moss = store.plant(nickname: "Mossy", acquired: day(2026, 11, 1))
        let refs = RefTable()
        let plants: [JSONValue] = [.string(refs.ref(for: fern)), .string(refs.ref(for: moss))]
        let row = try ProjectTools.createProject.propose(input(plants: plants), refs, toolContext(store)).get()[0]

        store.context.delete(fern)
        store.save()

        XCTAssertNil(row.precheck(toolContext(store)))
        let result = row.apply(toolContext(store))
        XCTAssertTrue(result.contains("1 of the plants no longer exist"), result)
        store.save()
        let project = try XCTUnwrap(Plans.open(store.household.projects ?? []).first)
        XCTAssertEqual((project.plants ?? []).map(\.displayName), ["Mossy"])
        XCTAssertEqual(Plans.items(.step, of: project).count, 3, "the rest of the project still lands")
    }

    func testAllPlantsDeletedStillCreatesTheProject() throws {
        let store = TestStore()
        let fern = store.plant(nickname: "Fernie", acquired: day(2026, 11, 1))
        let refs = RefTable()
        let row = try ProjectTools.createProject.propose(input(plants: [.string(refs.ref(for: fern))]), refs, toolContext(store)).get()[0]
        store.context.delete(fern)
        store.save()

        XCTAssertTrue(row.apply(toolContext(store)).hasPrefix("applied"))
        store.save()
        let project = try XCTUnwrap(Plans.open(store.household.projects ?? []).first)
        XCTAssertTrue((project.plants ?? []).isEmpty)
        XCTAssertEqual(Plans.items(.supply, of: project).count, 2)
    }

    func testBadInputIsAnErrorResult() {
        let store = TestStore()
        let context = toolContext(store)
        func error(_ value: JSONValue, file: StaticString = #filePath, line: UInt = #line) -> String? {
            if case .failure(let failure) = ProjectTools.createProject.propose(value, RefTable(), context) { return failure.message }
            XCTFail("expected an error", file: file, line: line)
            return nil
        }

        XCTAssertEqual(error(input(plants: ["p9"])), RefTable.unknown("p9", .plant).message)
        XCTAssertTrue(error(["steps": [], "supplies": [], "plant_refs": [], "budget": 5])?.contains("title") == true)
        XCTAssertTrue(error(input(budget: -5))?.contains("budget") == true)
        XCTAssertNotNil(error(input(supplies: [["name": "Pot"]])), "a supply without a cost")
        XCTAssertNotNil(error(input(supplies: [["name": "Pot", "cost": -3]])), "a negative cost")
        XCTAssertNotNil(error(input(supplies: [["name": " ", "cost": 3]])), "a blank name")
        let many = JSONValue.array((0...ProjectTools.maxItems).map { .string("Step \($0)") })
        var big = input()
        if case .object(var object) = big { object["steps"] = many; big = .object(object) }
        XCTAssertNotNil(error(big))
    }

    func testHandlerIsRegisteredByName() {
        XCTAssertEqual(ProjectTools.handlers.map(\.name), ["create_project"])
    }
}
