import CloudKit
import SwiftUI
import UserNotifications

@main
struct GreenhouseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let persistence = Persistence.shared

    init() {
        guard !Persistence.isRunningTests else { return }
        RemoteChangeObserver.shared.start()
        PhotoChangeObserver.shared.start()
        SiriPlantNames.shared.start()
        persistence.initializeCloudKitSchemaIfNeeded()
        #if DEBUG
        DemoData.seedIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.managedObjectContext, persistence.viewContext)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !Persistence.isRunningTests { NotificationPlanner.reschedule() }
        }
    }
}

enum SettingsKey {
    static func driftKeep(_ id: UUID) -> String { "careDrift.keep.\(id.uuidString)" }
    static func driftNever(_ id: UUID) -> String { "careDrift.never.\(id.uuidString)" }

    /// Your first name, shown on things you log ("Watered by Sam"). Per phone,
    /// so it isn't synced.
    static let myName = "myName"
    /// Plant-page sections folded away on this phone, one title per line.
    static let collapsedPlantSections = "collapsedPlantSections"
    /// Whether Plants-tab tiles show their watering chip. Per phone, and only
    /// visual: reminders and the Care tab don't change.
    static let showCareBadges = "showCareBadges"
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Silent CloudKit pushes are how this phone hears about the other
        // phone's changes while the app is in the background.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    // Show reminders even when the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    // A tapped photo check-in (or its "Open camera" action) opens the
    // check-in camera for that plant; a tapped anniversary opens the plant's
    // page. This also runs when the tap launched the app, before any screen
    // is up, so the request waits in the router until MainTabView / PlantsView
    // picks it up. The other two check-in actions run in the background and
    // only change this phone's plan.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard let tap = NotificationTap.parse(identifier: request.identifier,
                                              userInfo: request.content.userInfo,
                                              action: response.actionIdentifier) else { return }
        switch tap {
        case .photoCheckIn(let plantID):
            let firedAt = response.notification.date
            await MainActor.run {
                NotificationRouter.shared.photoCheckIn = PhotoCheckInRequest(plantID: plantID, firedAt: firedAt, requestedAt: .now)
            }
        case .openPlant(let plantID):
            await MainActor.run { NotificationRouter.shared.openPlant = plantID }
        case .remindWeekend(let plantID):
            await NotificationPlanner.remindThisWeekend(plantID: plantID)
        case .stop(let plantID):
            await NotificationPlanner.mute(plantID: plantID)
        }
    }
}

/// What a tapped notification (or one of its buttons) asks for, read from its
/// id, userInfo and action. Pure, so it's testable.
enum NotificationTap: Equatable {
    case photoCheckIn(UUID)
    case openPlant(UUID)
    case remindWeekend(UUID)
    case stop(UUID)

    static func parse(identifier: String, userInfo: [AnyHashable: Any], action: String) -> NotificationTap? {
        guard let raw = userInfo[NotificationPlanner.plantIDKey] as? String,
              let plantID = UUID(uuidString: raw) else { return nil }
        if identifier.hasPrefix(NotificationPlanner.anniversaryPrefix) {
            return action == UNNotificationDefaultActionIdentifier ? .openPlant(plantID) : nil
        }
        guard identifier.hasPrefix(NotificationPlanner.photoCheckInPrefix) else { return nil }
        switch action {
        case UNNotificationDefaultActionIdentifier, NotificationPlanner.openCameraAction: return .photoCheckIn(plantID)
        case NotificationPlanner.remindWeekendAction: return .remindWeekend(plantID)
        case NotificationPlanner.stopAction: return .stop(plantID)
        default: return nil
        }
    }
}

/// Hands a tapped notification's plant from the app delegate to the screens.
@MainActor
final class NotificationRouter: ObservableObject {
    static let shared = NotificationRouter()
    /// Set by a tapped photo check-in; MainTabView clears it once the camera
    /// is up, or once it's expired (see `PhotoCheckInRequest.lifetime`).
    @Published var photoCheckIn: PhotoCheckInRequest?
    /// Set by a tapped anniversary; the Plants tab pushes that plant's page
    /// and clears it.
    @Published var openPlant: UUID?
}

/// Receives the household invite when someone taps the iCloud link. iOS hands
/// it to the scene delegate, which SwiftUI doesn't expose, hence this class.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    // The app was not running: the invite arrives with the launch.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            Persistence.shared.acceptShare(metadata)
        }
    }

    // The app was already running.
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        Persistence.shared.acceptShare(cloudKitShareMetadata)
    }
}
