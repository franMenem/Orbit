import Foundation
import os

nonisolated struct NotificationInput: Sendable {
    let issues: [IssueFacts]
    let toggles: NotificationToggles
}

/// Applies the planner's output to a notification centre as a diff.
/// Passes never overlap: a request that arrives during a pass queues exactly
/// one more pass, which reads the input afresh.
@MainActor
final class NotificationScheduler {
    private let center: (any NotificationCenterClient)?
    private let input: @MainActor () -> NotificationInput?
    private let now: @Sendable () -> Date
    private let calendar: @Sendable () -> Calendar

    private var isRunning = false
    private var rerunRequested = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    private static let log = Logger(subsystem: "com.fran.Orbit", category: "Notifications")

    init(center: (any NotificationCenterClient)?,
         input: @escaping @MainActor () -> NotificationInput?,
         now: @escaping @Sendable () -> Date = { .now },
         calendar: @escaping @Sendable () -> Calendar = { .autoupdatingCurrent }) {
        self.center = center
        self.input = input
        self.now = now
        self.calendar = calendar
    }

    var hasCenter: Bool { center != nil }

    /// Asks for a recalculation. If one is running, a single one is queued and
    /// the newest input wins.
    func requestRecalculation() {
        guard center != nil else { return }
        if isRunning {
            rerunRequested = true
            return
        }
        isRunning = true
        Task { await drain() }
    }

    /// Asks for a recalculation and waits until none is running or queued.
    func recalculateAndWait() async {
        requestRecalculation()
        guard isRunning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func drain() async {
        repeat {
            rerunRequested = false
            await runPass()
        } while rerunRequested
        isRunning = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - One pass

    private func runPass() async {
        guard let center, let input = input() else { return }
        let now = now()
        let calendar = calendar()   // read afresh: the time zone may have changed

        let plan: [PlannedNotice]
        if await center.authorization() == .authorized {
            plan = NotificationPlanner.plan(issues: input.issues, now: now,
                                            calendar: calendar, toggles: input.toggles)
        } else {
            plan = []
        }

        let pending = await center.pending()
        let delivered = await center.delivered()
        let planIDs = Set(plan.map(\.id))

        func stillTrue(_ notice: StoredNotice) -> Bool {
            NotificationPlanner.isStillTrue(notice, issues: input.issues, now: now,
                                            calendar: calendar, toggles: input.toggles)
        }

        // Pending notices that are not in the plan. A one-off whose moment has
        // passed was never delivered (the Mac slept through it): keep it while
        // it is still true. Removals of those go first.
        var passedRemovals: [String] = []
        var otherRemovals: [String] = []
        for notice in pending where !planIDs.contains(notice.id) {
            if NotificationPlanner.hasPassed(notice, now: now, calendar: calendar) {
                if !stillTrue(notice) { passedRemovals.append(notice.id) }
            } else {
                otherRemovals.append(notice.id)
            }
        }
        if !passedRemovals.isEmpty { await center.removePending(ids: passedRemovals) }
        if !otherRemovals.isEmpty { await center.removePending(ids: otherRemovals) }

        // Withdraw delivered notices that are no longer true. Delivered
        // summaries are judged apart: one stays until a newer one arrives, so
        // only the legacy one, a toggled-off one, one with a newer delivered
        // summary or one more than a day old goes (none may come to replace it).
        // Pending legacy summaries were removed above (never in the plan).
        // This goes before the adds: a re-dated reminder keeps its id, so the
        // old delivered one must be gone before the new one is added.
        let yesterday = DayStamp(now, calendar: calendar).adding(days: -1, calendar: calendar)
        let newestSummary = delivered.filter { $0.kind == .summary }.compactMap(\.fireDay).max()
        let staleDelivered = delivered.filter { notice in
            if notice.kind == .summary {
                guard input.toggles.summary, let day = notice.fireDay else { return true }
                return day < yesterday || day < (newestSummary ?? day)
            }
            return !stillTrue(notice)
        }.map(\.id)
        if !staleDelivered.isEmpty { await center.removeDelivered(ids: staleDelivered) }
        let staleIDs = Set(staleDelivered)

        // Adds. Same id replaces, so a changed notice is never removed first.
        let pendingFingerprints = Dictionary(pending.map { ($0.id, $0.fingerprint) },
                                             uniquingKeysWith: { _, last in last })
        // Never add an id that is delivered right now and still valid: the
        // centre would drop the delivered one. The planner's `moment > now` filter does not cover a
        // clock or time zone that went backwards, so check the centre afresh.
        let deliveredIDs = Set((await center.delivered()).map(\.id))
        var skippedIDs: Set<String> = []
        for notice in plan where pendingFingerprints[notice.id] != notice.fingerprint {
            if deliveredIDs.contains(notice.id), !staleIDs.contains(notice.id) {
                skippedIDs.insert(notice.id)
                continue
            }
            do {
                try await center.add(notice)
            } catch {
                Self.log.error("Could not add \(notice.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        // Confirm once. A mismatch is logged, never retried.
        let confirmed = Dictionary((await center.pending()).map { ($0.id, $0.fingerprint) },
                                   uniquingKeysWith: { _, last in last })
        let later = self.now()
        let missing = plan.filter {
            !skippedIDs.contains($0.id)
                && confirmed[$0.id] != $0.fingerprint
                && !NotificationPlanner.hasPassed($0.stored, now: later, calendar: calendar)
        }.map(\.id)
        if !missing.isEmpty {
            Self.log.error("Pending notices do not match the plan after a pass: \(missing.joined(separator: ", "), privacy: .public)")
        }
    }
}
