#if os(macOS)
import AppKit
import UserNotifications

/// Registers the notification-centre delegate before launch finishes (so the
/// tap that cold-launches the app is delivered) and postpones quitting until
/// the notifications have had a last recalculation, without blocking the main thread.
final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !InboxImporter.isRunningUnderTests else { return }
        UNUserNotificationCenter.current().delegate = NotificationTapHandler.shared
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !InboxImporter.isRunningUnderTests else { return }
        NotificationTapHandler.shared.launchDidFinish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let coordinator = NotificationCoordinator.shared
        guard coordinator.isActive else { return .terminateNow }
        Task { @MainActor in
            await coordinator.finalRecalculation()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#endif
