import SwiftUI
import AppKit
import UserNotifications

@main
struct PRBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environmentObject(store)
        } label: {
            MenuBarLabel(
                waitingOnYou: store.waitingOnYouCount,
                myPRs: store.myPRsCount,
                countMyPRs: store.menuBarCountsMyPRs,
                severity: store.topSeverity,
                hasError: store.lastError != nil
            )
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    let waitingOnYou: Int
    let myPRs: Int
    let countMyPRs: Bool
    let severity: Severity?
    let hasError: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 3) {
            if hasError {
                Image(systemName: "exclamationmark.triangle")
            } else {
                Image(nsImage: MenuBarIcon.image(dot: severity, darkMenuBar: colorScheme == .dark))
            }
            if count > 0 {
                Text("\(count)").monospacedDigit()
            }
        }
    }

    /// The number is people waiting on you (plus your PRs if that setting is on).
    /// The dot's color is the most urgent thing in the inbox.
    private var count: Int { countMyPRs ? waitingOnYou + myPRs : waitingOnYou }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, no app menu (also when launched via `swift run`).
        NSApp.setActivationPolicy(.accessory)
        if Notifier.isAvailable {
            UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
            Notifier.requestAuthorization()
        }
    }
}

/// Kept separate from the app delegate so it stays nonisolated (UNUserNotificationCenter calls it off the main thread).
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let link = response.notification.request.content.userInfo["url"] as? String,
           let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
