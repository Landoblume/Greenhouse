import XCTest
@testable import Greenhouse

/// v1.7.6: changing a plant's species after it was added.
final class ChangeSpeciesTests: XCTestCase {
    func testPickingFromTheListSetsAllThreeNames() {
        let store = TestStore()
        let plant = store.plant(acquired: day(2026, 1, 1))
        let pothos = SpeciesCatalog.shared.search("pothos").first!
        PlantFactory.setSpecies(of: plant, to: pothos, typed: "")
        XCTAssertEqual(plant.scientificName, pothos.latin)
        XCTAssertEqual(plant.commonName, pothos.primaryCommonName)
        XCTAssertEqual(plant.species?.id, pothos.id)
        XCTAssertEqual(PlantFilter.genus(of: plant), "Epipremnum")
    }

    func testTypedNameDropsTheOldCatalogEntry() {
        let store = TestStore()
        let plant = store.plant(acquired: day(2026, 1, 1))
        XCTAssertNotNil(plant.species)
        PlantFactory.setSpecies(of: plant, to: nil, typed: "  Hoya kerrii ")
        XCTAssertEqual(plant.scientificName, "Hoya kerrii")
        XCTAssertNil(plant.commonName)
        XCTAssertNil(plant.species)
    }

    func testBlankTypedNameChangesNothing() {
        let store = TestStore()
        let plant = store.plant(acquired: day(2026, 1, 1))
        let before = (plant.scientificName, plant.commonName, plant.catalogID)
        PlantFactory.setSpecies(of: plant, to: nil, typed: "   ")
        XCTAssertEqual(plant.scientificName, before.0)
        XCTAssertEqual(plant.commonName, before.1)
        XCTAssertEqual(plant.catalogID, before.2)
    }

    func testWateringIntervalStaysWhenSpeciesChanges() {
        let store = TestStore()
        let plant = store.plant(acquired: day(2026, 1, 1))
        let intervals = plant.activeTasks.map(\.intervalCount)
        PlantFactory.setSpecies(of: plant, to: SpeciesCatalog.shared.search("pothos").first!, typed: "")
        XCTAssertEqual(plant.activeTasks.map(\.intervalCount), intervals)
    }
}
