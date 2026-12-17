#if os(macOS)
import AppKit

/// Postpones quitting until the notifications have had a last recalculation,
/// without blocking the main thread.
final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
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
