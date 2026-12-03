import CoreData
import XCTest
@testable import Greenhouse

/// Project pages: steps, supplies, costs and details, and the archive of done ones.
final class ProjectTests: XCTestCase {
    private func project(_ store: TestStore) -> Project {
        Plans.addProject(title: "Paint the greenhouse", notes: nil, targetDate: nil, plants: [], collection: nil,
                         household: store.household, context: store.context, persistence: store.persistence)
    }

    func testStepsAndSuppliesAddUp() {
        let store = TestStore()
        let paint = project(store)
        func add(_ kind: ProjectItemKind, _ title: String, cost: Double = 0) -> ProjectItem? {
            Plans.addItem(kind, title: title, cost: cost, to: paint, household: store.household,
                          context: store.context, persistence: store.persistence)
        }
        let sand = add(.step, "Sand the frame")
        _ = add(.step, "Prime")
        XCTAssertNil(add(.step, "   "), "blank lines aren't added")
        let paintCans = add(.supply, "Spray paint", cost: 32)
        _ = add(.supply, "Drop cloth", cost: 12.5)
        sand?.isDone = true
        paintCans?.isDone = true

        XCTAssertEqual(Plans.items(.step, of: paint).map(\.title), ["Sand the frame", "Prime"])
        XCTAssertEqual(Plans.stepProgress(of: paint).done, 1)
        XCTAssertEqual(Plans.stepProgress(of: paint).total, 2)
        XCTAssertEqual(Plans.estimatedCost(of: paint), 44.5)
        XCTAssertEqual(Plans.spent(on: paint), 32)

        Plans.updateDetails(paint, budget: 60, place: "  Back patio ", link: "")
        XCTAssertEqual(ProjectSummary.parts(for: paint), ["1 of 2 steps", "\(ProjectSummary.money(32)) of \(ProjectSummary.money(60)) spent"])
        XCTAssertEqual(paint.place, "Back patio")
        XCTAssertNil(paint.link)
    }

    func testDeletingAProjectDeletesItsItems() {
        let store = TestStore()
        let paint = project(store)
        Plans.addItem(.step, title: "Sand", to: paint, household: store.household, context: store.context, persistence: store.persistence)
        store.save()

        store.context.delete(paint)
        store.save()

        XCTAssertEqual(try store.context.count(for: NSFetchRequest<ProjectItem>(entityName: "ProjectItem")), 0)
    }

    func testMovingHouseholdsBringsStepsAndDetails() throws {
        let store = TestStore()
        let joined = store.persistence.createHousehold(name: "Joined", in: store.context)
        let paint = project(store)
        Plans.updateDetails(paint, budget: 60, place: "Patio", link: "example.com")
        Plans.addItem(.supply, title: "Paint", cost: 32, to: paint, household: store.household,
                      context: store.context, persistence: store.persistence)
        store.save()

        HouseholdMerge.move(store.household, into: joined, context: store.context, persistence: store.persistence)
        store.save()

        let moved = try XCTUnwrap(joined.projects?.first)
        XCTAssertEqual(moved.budget, 60)
        XCTAssertEqual(moved.place, "Patio")
        XCTAssertEqual(Plans.items(.supply, of: moved).map(\.title), ["Paint"])
        XCTAssertEqual(Plans.estimatedCost(of: moved), 32)
    }

    func testAddingAPlantToProjectsFromItsSide() {
        let store = TestStore()
        let fern = store.plant("nephrolepis-exaltata", acquired: day(2026, 3, 1))
        let paint = project(store)
        let old = project(store)
        let unrelated = project(store)
        Plans.setDone(old, true)
        Plans.setDone(unrelated, true)
        old.mutableSetValue(forKey: "plants").add(fern)

        XCTAssertEqual(Set(Plans.projectChoices(for: fern, in: store.household)), [paint, old],
                       "finished projects show only if the plant is already in them")

        Plans.setProjects(of: fern, to: [paint])
        XCTAssertEqual(paint.plants, [fern])
        XCTAssertEqual(old.plants ?? [], [])
    }

    // MARK: - Archive

    func testDoneProjectsLeaveTheOpenList() {
        let store = TestStore()
        let paint = project(store)
        let shelf = project(store)
        let pots = project(store)
        Plans.setState(shelf, .inProgress, at: day(2026, 10, 1))
        Plans.setDone(pots, true, at: day(2026, 10, 5))

        XCTAssertEqual(Plans.open([paint, pots, shelf]), [shelf, paint], "in progress first, done ones gone")
        XCTAssertEqual(Plans.archived([paint, pots, shelf]), [pots])
    }

    func testJustDoneProjectLingersInItsPlace() {
        let store = TestStore()
        let paint = project(store)
        let shelf = project(store)
        let pots = project(store)
        Plans.setState(shelf, .inProgress, at: day(2026, 10, 1))
        XCTAssertEqual(Plans.open([paint, pots, shelf]), [shelf, paint, pots])

        // Shelf was just ticked: it stays where it was (not sorted to the end)
        // while the "Archived" moment plays. Pots was done earlier, so it's gone.
        Plans.setDone(shelf, true, at: day(2026, 10, 9))
        Plans.setDone(pots, true, at: day(2026, 10, 5))
        XCTAssertEqual(Plans.open([paint, pots, shelf], keeping: [shelf.objectID]), [shelf, paint])
        XCTAssertEqual(Plans.open([paint, pots, shelf]), [paint], "once the moment ends it leaves")
        // Keeping an open project changes nothing.
        XCTAssertEqual(Plans.open([paint], keeping: [paint.objectID]), [paint])
    }

    func testArchiveIsNewestDoneFirstWithTiesByUUID() {
        let store = TestStore()
        let older = project(store)
        let newer = project(store)
        let tieA = project(store)
        let tieB = project(store)
        Plans.setDone(older, true, at: day(2026, 9, 1))
        Plans.setDone(newer, true, at: day(2026, 11, 1))
        Plans.setDone(tieA, true, at: day(2026, 10, 1))
        Plans.setDone(tieB, true, at: day(2026, 10, 1))
        tieA.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000002")
        tieB.uuid = UUID(uuidString: "00000000-0000-0000-0000-000000000001")

        XCTAssertEqual(Plans.archived([older, tieA, newer, tieB]), [newer, tieB, tieA, older])
        XCTAssertEqual(Plans.archived([tieB, older, tieA, newer]), [newer, tieB, tieA, older], "input order doesn't matter")
    }

    func testBringingBackAProjectReturnsItWhereItWas() {
        let store = TestStore()
        let paint = project(store)
        Plans.setState(paint, .inProgress, at: day(2026, 10, 1))
        Plans.setState(paint, .done, at: day(2026, 10, 9))
        XCTAssertEqual(Plans.archived([paint]), [paint])

        // Settings → Archived projects → Bring back, the same as unticking its circle.
        Plans.setDone(paint, false)

        XCTAssertEqual(Plans.archived([paint]), [])
        XCTAssertEqual(Plans.open([paint]), [paint])
        XCTAssertNil(paint.doneAt)
        XCTAssertEqual(Plans.state(of: paint), .inProgress, "it keeps its start date")
    }

    func testDoneProjectsLeaveThePlantPageAndTileButStayInEditChoices() {
        let store = TestStore()
        let fern = store.plant("nephrolepis-exaltata", acquired: day(2026, 3, 1))
        let paint = Plans.addProject(title: "Paint", notes: nil, targetDate: nil, plants: [fern], collection: nil,
                                     household: store.household, context: store.context, persistence: store.persistence)
        let shelf = Plans.addProject(title: "Shelf", notes: nil, targetDate: nil, plants: [fern], collection: nil,
                                     household: store.household, context: store.context, persistence: store.persistence)
        Plans.setState(paint, .inProgress, at: day(2026, 10, 1))
        XCTAssertEqual(Plans.open(fern.projects ?? []), [paint, shelf])
        XCTAssertTrue(Plans.isInActiveProject(fern))

        Plans.setState(paint, .done, at: day(2026, 10, 9))

        XCTAssertEqual(Plans.open(fern.projects ?? []), [shelf], "the plant page's Projects section")
        XCTAssertFalse(Plans.isInActiveProject(fern), "no green edge on the tile")
        XCTAssertEqual(Set(Plans.projectChoices(for: fern, in: store.household)), [paint, shelf],
                       "Edit plant still lists it so it can be unticked")
    }
}
