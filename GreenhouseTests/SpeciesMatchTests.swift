import XCTest
@testable import Greenhouse

final class SpeciesMatchTests: XCTestCase {
    private let base = "Epipremnum aureum"
    private let full = "Epipremnum aureum 'Marble Queen'"

    private func match(_ latin: String, cultivar: String? = nil, common: String = "Unknown",
                       entries: [String]) -> SpeciesMatch {
        let species = entries.map {
            Species(id: $0, latin: $0, common: ["Pothos"], zoneMin: 10, zoneMax: 12,
                    light: "Bright", waterDays: 7, frost: "tender", source: nil, verified: nil)
        }
        let candidate = SpeciesCandidate(latin: latin, common: common, cultivar: cultivar, confidence: .high)
        return SpeciesMatch(candidate, catalog: SpeciesCatalog(species: species, source: "Test"))
    }

    func testCultivarWinsOverPlainSpecies() {
        XCTAssertEqual(match(base, cultivar: "Marble Queen", entries: [base, full]).species?.latin, full)
    }

    func testCultivar() {
        XCTAssertEqual(match(base, cultivar: "Marble Queen", entries: [full]).species?.latin, full)
    }

    func testFallsBackToBinomial() {
        XCTAssertEqual(match(full, entries: [base]).species?.latin, base)
    }

    func testCommonName() {
        XCTAssertEqual(match("Unknown", common: "Pothos", entries: [base]).species?.latin, base)
    }

    func testCustomLatin() {
        let result = match(base, cultivar: "Marble Queen", entries: [])
        XCTAssertNil(result.species)
        XCTAssertEqual(result.latin, full)
    }

    func testNormalization() {
        XCTAssertEqual(match(" ÉPIPREMNUM aureum ‘Marble Queen’ ", entries: [full]).species?.latin, full)
    }
}
