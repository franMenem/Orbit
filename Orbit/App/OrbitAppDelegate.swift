#if os(macOS)
import AppKit
import UserNotifications

/// Registers the notification-centre delegate before launch finishes (so the
/// tap that cold-launches the app is delivered) and postpones quitting until
/// the notifications have had a last recalculation, without blocking the main thread.
final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !InboxImporter.isRunningUnderTests else { return }
        if let running = Self.otherRunningInstance() {
            // Two copies would write to the same store and schedule the same notices.
            running.activate()
            exit(0)
        }
        UNUserNotificationCenter.current().delegate = NotificationTapHandler.shared
    }

    /// Another process of this same app (same bundle id), if one is already running.
    private static func otherRunningInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != ownPID && !$0.isTerminated }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !InboxImporter.isRunningUnderTests else { return }
        NotificationTapHandler.shared.launchDidFinish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A history upload writes to a database: quitting would cut it off halfway.
        if HistorySyncModel.blocksTermination { return .terminateCancel }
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
