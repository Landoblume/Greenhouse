import XCTest
@testable import Greenhouse

final class AssistantEntryTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "AssistantEntryTests")!
        defaults.removePersistentDomain(forName: "AssistantEntryTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "AssistantEntryTests")
    }

    func testButtonShowsByDefault() {
        XCTAssertTrue(AssistantEntry.showsButton(in: defaults))
    }

    func testHidingTheButtonIsRemembered() {
        AssistantEntry.hideButton(in: defaults)
        XCTAssertFalse(AssistantEntry.showsButton(in: defaults))
        XCTAssertEqual(defaults.object(forKey: AssistantKey.showButton) as? Bool, false)
    }

    func testToastPointsToSettings() {
        XCTAssertEqual(AssistantEntry.hiddenToast, "Bring it back in Settings.")
    }

    func testModelChoiceDefaultsToHaikuAndRoundTrips() {
        XCTAssertEqual(AssistantModel.current(in: defaults), .haiku)
        defaults.set(AssistantModel.sonnet.rawValue, forKey: AssistantKey.model)
        XCTAssertEqual(AssistantModel.current(in: defaults), .sonnet)
        XCTAssertFalse(AssistantModel.haiku.roughCost.isEmpty)
    }
}
