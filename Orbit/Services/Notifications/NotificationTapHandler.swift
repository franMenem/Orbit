import Foundation
import Observation
import SwiftData
import os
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
    /// A tap is waiting for a window to come forward. Separate from `issueID`:
    /// a tap on the daily summary needs a window but selects nothing.
    private(set) var windowNeeded = false

    init() {}

    func set(_ id: UUID) {
        issueID = id
        windowNeeded = true
    }

    /// A tap that selects nothing (the daily summary) still needs a window.
    func requestWindow() {
        windowNeeded = true
    }

    /// A window was brought forward or opened; the ticket (if any) stays pending
    /// for the window that claims it.
    func windowProvided() {
        windowNeeded = false
    }

    /// Returns the stored id once and clears it, so a second window gets nil.
    /// A window consuming it is the window the tap needed.
    func consume() -> UUID? {
        defer {
            issueID = nil
            windowNeeded = false
        }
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

/// Access point to `openWindow`, which only exists inside the scene graph.
/// `OrbitCommands` (macOS) registers it; the tap fallback uses it when no window is left.
/// Not macOS-gated: `OrbitApp` reads `windowID` on every platform.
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

#if os(macOS)

/// Receives the tap on a notice from the notification centre.
///
/// The delegate callbacks can arrive off the main thread: they are `nonisolated`,
/// copy out the (Sendable) ticket id, and only then hop to the main actor.
final class NotificationTapHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTapHandler(pending: .shared)

    /// How long a stored tap may wait for a window to claim it.
    static let fallbackDelay: Duration = .milliseconds(500)

    private static let log = Logger(subsystem: "com.fran.Orbit", category: "Notifications")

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
        if let id { pending.set(id) } else { pending.requestWindow() }
        NSApp.activate()
        if launchFinished { scheduleFallback() }
    }

    /// Called from `applicationDidFinishLaunching`. A tap that cold-launched the app
    /// waits for the first window; the fallback clock starts here.
    func launchDidFinish() {
        launchFinished = true
        if pending.windowNeeded { scheduleFallback() }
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
    /// Runs for summary taps too, which select nothing but still open Orbit.
    private func bringAWindowForward() {
        guard pending.windowNeeded else { return }
        pending.windowProvided()
        if !MainWindowOpener.shared.bringForwardOrOpen() {
            Self.log.error("A notification tap needed a window but no window opener was registered")
        }
    }
}

extension MainWindowOpener {
    /// Brings a main window forward, or opens one when none is left. False when
    /// one had to be opened and no opener was registered.
    @discardableResult
    func bringForwardOrOpen() -> Bool {
        let window = NSApp.orderedWindows.first { $0.canBecomeMain && !Self.isSettingsWindow($0) }
        guard let window else { return open() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    private static func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true
    }
}
#endif
