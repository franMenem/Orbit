import Foundation
import Observation
import SwiftData
#if os(macOS)
import AppKit
import UserNotifications
#endif

/// The ticket of the notice the user tapped, waiting for a window to show it.
/// The notification-centre delegate writes it; exactly one window consumes it.
@MainActor @Observable
final class PendingNotificationTap {
    static let shared = PendingNotificationTap()

    private(set) var issueID: UUID?

    init() {}

    func set(_ id: UUID) {
        issueID = id
    }

    /// Returns the stored id once and clears it, so a second window gets nil.
    func consume() -> UUID? {
        defer { issueID = nil }
        return issueID
    }
}

/// The live ticket with that id, or nil if it does not exist or was deleted.
@MainActor
func resolveTappedIssue(_ id: UUID, in context: ModelContext) -> Issue? {
    var descriptor = FetchDescriptor<Issue>(predicate: #Predicate { $0.id == id })
    descriptor.fetchLimit = 1
    guard let issue = (try? context.fetch(descriptor))?.first, issue.isLive else { return nil }
    return issue
}

#if os(macOS)

/// Access point to `openWindow`, which only exists inside the scene graph.
/// `OrbitCommands` registers it; the tap fallback uses it when no window is left.
/// If macOS turns out to restore the window by itself, delete this and the
/// `open` branch of `NotificationTapHandler.bringAWindowForward()`.
@MainActor
final class MainWindowOpener {
    static let shared = MainWindowOpener()
    static let windowID = "main"

    private var opener: (() -> Void)?

    func register(_ opener: @escaping () -> Void) { self.opener = opener }

    /// False when nothing has been registered yet.
    @discardableResult
    func open() -> Bool {
        guard let opener else { return false }
        opener()
        return true
    }
}

/// Receives the tap on a notice from the notification centre.
///
/// The delegate callbacks can arrive off the main thread: they are `nonisolated`,
/// copy out the (Sendable) ticket id, and only then hop to the main actor.
final class NotificationTapHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTapHandler(pending: .shared)

    /// How long a stored tap may wait for a window to claim it.
    static let fallbackDelay: Duration = .milliseconds(500)

    private let pending: PendingNotificationTap
    private var launchFinished = false
    private var fallback: Task<Void, Never>?

    init(pending: PendingNotificationTap) {
        self.pending = pending
    }

    /// Extracts the ticket from a notice's `userInfo`. nil for the summary or bad data.
    nonisolated static func issueID(from userInfo: [AnyHashable: Any]) -> UUID? {
        (userInfo["orbit.issue"] as? String).flatMap(UUID.init(uuidString:))
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = Self.issueID(from: response.notification.request.content.userInfo)
        Task { @MainActor in
            NotificationTapHandler.shared.tapped(id)
        }
        completionHandler()
    }

    // MARK: Main-actor side

    private func tapped(_ id: UUID?) {
        if let id { pending.set(id) }
        NSApp.activate()
        if id != nil, launchFinished { scheduleFallback() }
    }

    /// Called from `applicationDidFinishLaunching`. A tap that cold-launched the app
    /// waits for the first window; the fallback clock starts here.
    func launchDidFinish() {
        launchFinished = true
        if pending.issueID != nil { scheduleFallback() }
    }

    private func scheduleFallback() {
        fallback?.cancel()
        fallback = Task { [weak self] in
            try? await Task.sleep(for: Self.fallbackDelay)
            guard !Task.isCancelled else { return }
            self?.bringAWindowForward()
        }
    }

    /// Nobody consumed the tap (no active window): wake up a window, or open one.
    private func bringAWindowForward() {
        guard pending.issueID != nil else { return }
        let window = NSApp.orderedWindows.first { $0.canBecomeMain && !Self.isSettingsWindow($0) }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            MainWindowOpener.shared.open()
        }
    }

    private static func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true
    }
}
#endif
