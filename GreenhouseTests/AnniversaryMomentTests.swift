import UserNotifications
import XCTest
@testable import Greenhouse

/// The Plants-tab anniversary puff (once a day per plant) and the anniversary
/// notification opening its plant.
final class AnniversaryMomentTests: XCTestCase {
    private let calendar = Calendar.current

    // MARK: Once a day

    func testDecidePlaysOncePerPlantPerDay() {
        let monty = UUID(), pip = UUID()
        let first = ConfettiDayLedger.decide(stored: [:], plantID: monty, today: "2026-11-21")
        XCTAssertTrue(first.plays)
        XCTAssertEqual(first.updated, [monty.uuidString: "2026-11-21"])

        let again = ConfettiDayLedger.decide(stored: first.updated, plantID: monty, today: "2026-11-21")
        XCTAssertFalse(again.plays)
        XCTAssertEqual(again.updated, first.updated)

        // Another plant has its own turn.
        let other = ConfettiDayLedger.decide(stored: first.updated, plantID: pip, today: "2026-11-21")
        XCTAssertTrue(other.plays)
        XCTAssertEqual(other.updated.count, 2)
    }

    func testDecideDropsOldDaysAndIgnoresMissingID() {
        let monty = UUID(), old = UUID()
        let stored = [monty.uuidString: "2025-11-21", old.uuidString: "2026-11-20"]
        let next = ConfettiDayLedger.decide(stored: stored, plantID: monty, today: "2026-11-21")
        XCTAssertTrue(next.plays)
        XCTAssertEqual(next.updated, [monty.uuidString: "2026-11-21"])

        let none = ConfettiDayLedger.decide(stored: stored, plantID: nil, today: "2026-11-21")
        XCTAssertFalse(none.plays)
        XCTAssertEqual(none.updated, stored)
    }

    func testShouldPlayStoresTheDayAndKeepsTheBannersLedgerSeparate() throws {
        let suite = "AnniversaryMomentTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monty = UUID()
        let morning = day(2026, 11, 21, hour: 8)

        XCTAssertTrue(ConfettiDayLedger.shouldPlay(key: ConfettiDayLedger.tileKey, plantID: monty, now: morning, defaults: defaults))
        XCTAssertFalse(ConfettiDayLedger.shouldPlay(key: ConfettiDayLedger.tileKey, plantID: monty, now: day(2026, 11, 21, hour: 22), defaults: defaults))
        // The plant page's drift hasn't been used up by the tile's puff.
        XCTAssertTrue(PlantPage.ConfettiLedger.shouldPlay(plantID: monty, now: morning, defaults: defaults))
        // Next year it plays again.
        XCTAssertTrue(ConfettiDayLedger.shouldPlay(key: ConfettiDayLedger.tileKey, plantID: monty, now: day(2027, 11, 21), defaults: defaults))
    }

    // MARK: Notification routing

    func testAnniversaryRequestCarriesThePlantID() throws {
        let store = TestStore()
        let plant = store.plant(nickname: "Monty", acquired: day(2024, 11, 21))
        let note = NotificationPlanner.nextAnniversary(of: plant, after: day(2026, 11, 1), hour: 9, minute: 0, calendar: calendar)
        XCTAssertEqual(note?.opensPlantID, plant.uuid)
        XCTAssertNil(note?.plantID, "no check-in category or thumbnail for an anniversary")
        XCTAssertTrue(note?.id.hasPrefix(NotificationPlanner.anniversaryPrefix) ?? false)
    }

    func testTappingAnAnniversaryOpensItsPlant() throws {
        let store = TestStore()
        let plant = store.plant(nickname: "Monty", acquired: day(2024, 11, 21))
        let note = NotificationPlanner.nextAnniversary(of: plant, after: day(2026, 11, 1), hour: 9, minute: 0, calendar: calendar)
        let id = try XCTUnwrap(plant.uuid)
        let noteID = try XCTUnwrap(note).id
        let info: [AnyHashable: Any] = [NotificationPlanner.plantIDKey: id.uuidString]

        XCTAssertEqual(NotificationTap.parse(identifier: noteID, userInfo: info,
                                             action: UNNotificationDefaultActionIdentifier), .openPlant(id))
        // Dismissing it isn't a tap.
        XCTAssertNil(NotificationTap.parse(identifier: noteID, userInfo: info,
                                           action: UNNotificationDismissActionIdentifier))
    }

    func testAnniversaryWithoutAPlantIDOrWithABadOneRoutesNowhere() {
        let id = "\(NotificationPlanner.anniversaryPrefix)\(UUID().uuidString)-2026"
        XCTAssertNil(NotificationTap.parse(identifier: id, userInfo: [:], action: UNNotificationDefaultActionIdentifier))
        XCTAssertNil(NotificationTap.parse(identifier: id, userInfo: [NotificationPlanner.plantIDKey: "nope"],
                                           action: UNNotificationDefaultActionIdentifier))
    }

    func testPhotoCheckInsRouteAsBefore() {
        let plantID = UUID()
        let info: [AnyHashable: Any] = [NotificationPlanner.plantIDKey: plantID.uuidString]
        let checkIn = "\(NotificationPlanner.photoCheckInPrefix)\(plantID.uuidString)-1"
        XCTAssertEqual(NotificationTap.parse(identifier: checkIn, userInfo: info, action: UNNotificationDefaultActionIdentifier), .photoCheckIn(plantID))
        XCTAssertEqual(NotificationTap.parse(identifier: checkIn, userInfo: info, action: NotificationPlanner.openCameraAction), .photoCheckIn(plantID))
        XCTAssertEqual(NotificationTap.parse(identifier: checkIn, userInfo: info, action: NotificationPlanner.remindWeekendAction), .remindWeekend(plantID))
        XCTAssertEqual(NotificationTap.parse(identifier: checkIn, userInfo: info, action: NotificationPlanner.stopAction), .stop(plantID))
        // Care reminders carry no plant to open.
        XCTAssertNil(NotificationTap.parse(identifier: "task-abc", userInfo: info, action: UNNotificationDefaultActionIdentifier))
    }
}
