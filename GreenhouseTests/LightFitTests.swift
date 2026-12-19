import XCTest
@testable import Greenhouse

final class LightFitTests: XCTestCase {
    private func species(_ light: String) -> Species {
        Species(id: "sample", latin: "Sample", common: [], zoneMin: 1, zoneMax: 10,
                light: light, waterDays: 7, frost: "tender", source: nil, verified: nil)
    }

    func testReadingOverridesSource() {
        let bright = species("Bright, indirect")
        XCTAssertNil(LightFit.check(species: bright, lightSource: .northWindow, lastLux: 12_000))
        XCTAssertEqual(LightFit.check(species: bright, lightSource: .northWindow, lastLux: 30_000)?.direction, .tooBright)
        XCTAssertEqual(LightFit.check(species: bright, lightSource: .fullSun, lastLux: 0)?.direction, .tooDim)
        XCTAssertEqual(LightFit.check(species: bright, lightSource: nil, lastLux: 500)?.direction, .tooDim)
    }

    func testClearSourceMismatches() {
        XCTAssertEqual(LightFit.check(species: species("Full sun"), lightSource: .northWindow, lastLux: nil)?.direction, .tooDim)
        XCTAssertEqual(LightFit.check(species: species("Bright, indirect"), lightSource: .awayFromWindows, lastLux: nil)?.direction, .tooDim)
        XCTAssertEqual(LightFit.check(species: species("Low to medium, indirect"), lightSource: .fullSun, lastLux: nil)?.direction, .tooBright)
    }

    func testSuitableOrUncertainSpots() {
        let bright = species("Bright, indirect")
        for source in [LightSource.growLight, .eastWindow, .skylight] {
            XCTAssertNil(LightFit.check(species: bright, lightSource: source, lastLux: nil))
        }
        for lux in [10_000.0, 22_000.0] {
            XCTAssertNil(LightFit.check(species: bright, lightSource: .northWindow, lastLux: lux))
        }
    }

    func testMissingOrUnknownInputs() {
        XCTAssertNil(LightFit.check(species: nil, lightSource: nil, lastLux: nil))
        XCTAssertNil(LightFit.check(species: nil, lightSource: .fullSun, lastLux: 0))
        XCTAssertNil(LightFit.check(species: species("Full sun"), lightSource: nil, lastLux: nil))
        XCTAssertNil(LightFit.check(species: species("Unknown"), lightSource: .fullSun, lastLux: 0))
    }
}
