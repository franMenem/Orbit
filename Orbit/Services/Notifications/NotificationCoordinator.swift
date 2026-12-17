import Foundation
import SwiftData
import os
#if os(macOS)
import AppKit
#endif

extension IssueFacts {
    /// Only issues the interface can show: workspace → project → issue, all live.
    /// Fetching goes through the context, so unsaved changes are included.
    /// Throws when the fetch fails: an empty list would read as "no tickets" and
    /// make the next pass remove every notice.
    @MainActor
    static func collect(
        from context: ModelContext, calendar: Calendar,
        fetchWorkspaces: (ModelContext) throws -> [Workspace] = { try $0.fetch(FetchDescriptor<Workspace>()) }
    ) throws -> [IssueFacts] {
        let workspaces = try fetchWorkspaces(context)
        return workspaces.live.flatMap { workspace in
            workspace.unwrappedProjects.flatMap { project in
                project.unwrappedIssues.map { issue in
                    IssueFacts(
                        id: issue.id,
                        code: issue.code,
                        title: issue.title,
                        status: issue.status,
                        dueDay: issue.dueDate.map { DayStamp($0, calendar: calendar) }
                    )
                }
            }
        }
    }
}

// MARK: - Preferences

enum NotificationPrefs {
    static let summaryKey = "notifications.summaryEnabled"
    static let dueKey = "notifications.dueEnabled"

    /// Both default to on until the user turns them off in Settings.
    static func toggles(_ defaults: UserDefaults = .standard) -> NotificationToggles {
        NotificationToggles(
            summary: defaults.object(forKey: summaryKey) as? Bool ?? true,
            due: defaults.object(forKey: dueKey) as? Bool ?? true
        )
    }
}

// MARK: - Coordinator

/// Decides when notifications are recalculated, asks for permission once, and
/// finishes a last recalculation before the app quits. Reads tickets from the
/// context the UI gives it, never from one of its own.
@MainActor @Observable
final class NotificationCoordinator {
    static let shared = NotificationCoordinator(
        center: InboxImporter.isRunningUnderTests ? nil : NotificationCoordinator.systemCenter()
    )

    private static func systemCenter() -> (any NotificationCenterClient)? {
        #if os(macOS)
        SystemNotificationCenter()
        #else
        nil
        #endif
    }

    private(set) var authorization: NotificationAuthorization = .notDetermined

    var isActive: Bool { center != nil }

    @ObservationIgnored private let center: (any NotificationCenterClient)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var scheduler: NotificationScheduler?
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var permissionRequested = false

    private static let log = Logger(subsystem: "com.fran.Orbit", category: "Notifications")

    /// The one calendar source for day stamps and for the scheduler's "has it
    /// passed" checks. Tracks time-zone changes while Orbit is open.
    static let currentCalendar: @Sendable () -> Calendar = { .autoupdatingCurrent }

    init(center: (any NotificationCenterClient)?, defaults: UserDefaults = .standard,
         debounce: Duration = .seconds(1)) {
        self.center = center
        self.defaults = defaults
        self.debounce = debounce
        guard center != nil else { return }
        scheduler = NotificationScheduler(center: center, input: { [weak self] in
            self?.currentInput()
        }, calendar: Self.currentCalendar)
    }

    // MARK: Lifecycle

    /// Idempotent. Does nothing without a centre.
    func start(context: ModelContext) {
        guard center != nil, self.context == nil else { return }
        self.context = context

        observe(NotificationCenter.default, ModelContext.didSave, debounced: true)
        observe(NotificationCenter.default, .NSCalendarDayChanged)
        #if os(macOS)
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification)
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification)
        // Posted on the workspace's own centre, not on the default one.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        #endif

        requestRecalculation()
    }

    func settingsChanged() { requestRecalculation() }

    // MARK: Permission

    func refreshAuthorization() async {
        guard let center else { return }
        authorization = await center.authorization()
    }

    /// Fire and forget: nothing ever waits for the system prompt. Always issues a
    /// request, so an explicit click works even after the automatic one; the
    /// automatic path guards itself with `permissionRequested`.
    func requestPermission() {
        guard let center else { return }
        permissionRequested = true
        Task { [weak self] in
            _ = await center.requestAuthorization()
            await self?.refreshAuthorization()
            self?.requestRecalculation()
        }
    }

    // MARK: Quit

    /// Saves, then recalculates, giving up after `timeout`. Never waits for the
    /// permission prompt.
    func finalRecalculation(timeout: Duration = .seconds(2)) async {
        guard let scheduler, let context else { return }
        do {
            try context.save()
        } catch {
            Self.log.error("Final save failed, skipping recalculation: \(error.localizedDescription, privacy: .public)")
            return
        }
        let gate = OnceGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.continuation = continuation
            Task {
                await scheduler.recalculateAndWait()
                gate.open()
            }
            gate.timer = Task {
                try? await Task.sleep(for: timeout)
                gate.open()
            }
        }
    }

    // MARK: Internals

    private func requestRecalculation() {
        guard let scheduler else { return }
        Task { [weak self] in
            await scheduler.recalculateAndWait()
            await self?.requestPermissionIfNeeded()
        }
    }

    private func requestPermissionIfNeeded() async {
        guard !permissionRequested else { return }
        await refreshAuthorization()
        guard !permissionRequested, authorization == .notDetermined, let input = currentInput() else { return }
        let wouldSchedule = !NotificationPlanner.plan(
            issues: input.issues, now: .now, calendar: Self.currentCalendar(), toggles: input.toggles
        ).isEmpty
        if wouldSchedule { requestPermission() }
    }

    private func currentInput() -> NotificationInput? {
        guard let context else { return nil }
        do {
            return NotificationInput(
                issues: try IssueFacts.collect(from: context, calendar: Self.currentCalendar()),
                toggles: NotificationPrefs.toggles(defaults)
            )
        } catch {
            // nil makes the scheduler skip the pass instead of clearing every notice.
            Self.log.error("Could not read tickets, skipping this pass: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func observe(_ source: NotificationCenter, _ name: Notification.Name,
                         debounced: Bool = false) {
        let token = source.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if debounced { self.scheduleDebounced() } else { self.requestRecalculation() }
            }
        }
        observers.append((source, token))
    }

    /// Saves come in bursts; one recalculation after they settle.
    private func scheduleDebounced() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.requestRecalculation()
        }
    }
}

/// Resumes a continuation exactly once, from whichever of two tasks gets there first.
@MainActor
private final class OnceGate {
    var continuation: CheckedContinuation<Void, Never>?
    var timer: Task<Void, Never>?

    func open() {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel()
        continuation.resume()
    }
}
