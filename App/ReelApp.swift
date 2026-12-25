import ReelCore
import SwiftUI
import UserNotifications

@main
struct ReelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @AppStorage(Preference.appearance) private var appearance = Appearance.dark

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(AppModel.shared)
                .preferredColorScheme(appearance.colorScheme)
                .tint(Theme.accent)
                .onOpenURL { AppModel.shared.open($0) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: AppModel.shared.becameActive()
            case .background: AppModel.shared.enteredBackground()
            default: break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Created here, not with the first window: iOS may launch Reel without one
        // just to deliver finished downloads.
        AppModel.shared.start()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        AppModel.shared.backgroundCompletion = completionHandler
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.content.userInfo["titleID"] as? String
        await MainActor.run { AppModel.shared.reveal(titleID: id) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [] }
}
