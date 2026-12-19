import Foundation
import Testing
@testable import Orbit

@MainActor
struct NotificationSchedulerTests {

    // MARK: - Helpers

    private var cal: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!
        return cal
    }

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private let both = NotificationToggles(summary: true, due: true)
    private let dec17 = DayStamp(year: 2026, month: 12, day: 17)
    private let dec18 = DayStamp(year: 2026, month: 12, day: 18)
    private let dec19 = DayStamp(year: 2026, month: 12, day: 19)

    private func facts(_ id: UUID = UUID(), _ status: IssueStatus = .todo,
                       title: String = "Task", due: DayStamp? = nil) -> IssueFacts {
        IssueFacts(id: id, code: "ORB-1", title: title, status: status, dueDay: due)
    }

    private func summaryID(_ day: DayStamp) -> String { NotificationPlanner.summaryID(for: day) }

    private func dueID(_ id: UUID, _ suffix: String) -> String {
        "orbit.due.\(id.uuidString).\(suffix)"
    }

    /// Mutable input the scheduler reads on every pass.
    @MainActor final class InputBox {
        var issues: [IssueFacts]
        var toggles: NotificationToggles
        init(_ issues: [IssueFacts], _ toggles: NotificationToggles) {
            self.issues = issues
            self.toggles = toggles
        }
    }

    private func makeScheduler(_ center: FakeNotificationCenter, _ box: InputBox,
                               now: Date) -> NotificationScheduler {
        NotificationScheduler(
            center: center,
            input: { NotificationInput(issues: box.issues, toggles: box.toggles) },
            now: { now },
            calendar: { [cal] in cal }
        )
    }

    private func plan(_ issues: [IssueFacts], now: Date,
                      toggles: NotificationToggles? = nil) -> [PlannedNotice] {
        NotificationPlanner.plan(issues: issues, now: now, calendar: cal,
                                 toggles: toggles ?? both)
    }


    // MARK: - Tests

    @Test func firstRunAddsThePlan() async {
        let now = at(2026, 12, 17, 10, 0)
        let issues = [facts(due: dec19), facts()]
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, InputBox(issues, both), now: now)

        await scheduler.recalculateAndWait()

        let expected = plan(issues, now: now).map(\.stored).sorted { $0.id < $1.id }
        #expect(!expected.isEmpty)
        #expect(await center.pendingSorted() == expected)
    }

    @Test func identicalPendingIsNotReAdded() async {
        let now = at(2026, 12, 17, 10, 0)
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, InputBox([facts(due: dec19)], both), now: now)

        await scheduler.recalculateAndWait()
        let afterFirst = await center.addedIDs.count
        await scheduler.recalculateAndWait()

        #expect(afterFirst == 9)   // 7 summaries + 2 reminders
        #expect(await center.addedIDs.count == afterFirst)
    }

    @Test func changedTitleReplacesWithoutRemoving() async {
        let now = at(2026, 12, 17, 10, 0)
        let id = UUID()
        // Due tomorrow: only the "today" notice (Dec 18 8:00) is still ahead.
        let box = InputBox([facts(id, title: "Old", due: dec18)], both)
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, box, now: now)
        await scheduler.recalculateAndWait()
        let before = await center.addedIDs.count

        box.issues = [facts(id, title: "New", due: dec18)]
        await scheduler.recalculateAndWait()

        let added = await center.addedIDs.dropFirst(before)
        #expect(Array(added) == [dueID(id, "today")])
        #expect(await center.removedPendingIDs.isEmpty)
        let stored = await center.pendingSorted().first { $0.id == dueID(id, "today") }
        #expect(stored?.fingerprint.contains("New") == true)
    }

    @Test func doneIssueLosesItsPendingNotices() async {
        let now = at(2026, 12, 17, 10, 0)
        let id = UUID()
        let box = InputBox([facts(id, due: dec19)], both)
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, box, now: now)
        await scheduler.recalculateAndWait()

        box.issues = [facts(id, .done, due: dec19)]
        await scheduler.recalculateAndWait()

        let removed = await center.removedPendingIDs
        #expect(removed.contains(dueID(id, "tomorrow")))
        #expect(removed.contains(dueID(id, "today")))
        #expect(await center.pendingSorted().isEmpty)
    }

    @Test func reopenedIssueGetsNoticesBack() async {
        let now = at(2026, 12, 17, 10, 0)
        let id = UUID()
        let box = InputBox([facts(id, due: dec19)], both)
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, box, now: now)
        await scheduler.recalculateAndWait()
        box.issues = [facts(id, .done, due: dec19)]
        await scheduler.recalculateAndWait()
        let before = await center.addedIDs.count

        box.issues = [facts(id, .todo, due: dec19)]
        await scheduler.recalculateAndWait()

        let added = Set(await center.addedIDs.dropFirst(before))
        #expect(added.contains(dueID(id, "tomorrow")))
        #expect(added.contains(dueID(id, "today")))
        let ids = Set(await center.pendingSorted().map(\.id))
        #expect(ids.contains(dueID(id, "tomorrow")) && ids.contains(dueID(id, "today")))
    }

    @Test func pastPendingStillTrueIsKept() async {
        let id = UUID()
        let issue = facts(id, due: dec17)
        let seeded = plan([issue], now: at(2026, 12, 16, 7, 0))
            .filter { $0.kind == .dueToday }.map(\.stored)
        #expect(seeded.count == 1)
        let center = FakeNotificationCenter()
        await center.seedPending(seeded)
        let scheduler = makeScheduler(center, InputBox([issue], both),
                                      now: at(2026, 12, 17, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(!(await center.removedPendingIDs.contains(dueID(id, "today"))))
        #expect(await center.pendingSorted().contains { $0.id == dueID(id, "today") })
    }

    @Test func pastPendingNoLongerTrueIsRemoved() async {
        let id = UUID()
        let seeded = plan([facts(id, due: dec17)], now: at(2026, 12, 16, 7, 0))
            .filter { $0.kind == .dueToday }.map(\.stored)
        let center = FakeNotificationCenter()
        await center.seedPending(seeded)
        let scheduler = makeScheduler(center, InputBox([facts(id, .done, due: dec17)], both),
                                      now: at(2026, 12, 17, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedPendingIDs == [dueID(id, "today")])
    }

    @Test func summariesRemovedWheneverNotInPlan() async {
        let seeded = plan([facts()], now: at(2026, 12, 17, 7, 0)).map(\.stored)
        #expect(seeded.count == 7)
        let center = FakeNotificationCenter()
        await center.seedPending(seeded)
        let scheduler = makeScheduler(center, InputBox([facts(UUID(), .done)], both),
                                      now: at(2026, 12, 17, 7, 0))

        await scheduler.recalculateAndWait()

        #expect(Set(await center.removedPendingIDs) == Set(seeded.map(\.id)))
        #expect(await center.pendingSorted().isEmpty)
    }

    @Test func countChangeReAddsOnlyFutureSummariesAndKeepsTodaysDelivered() async {
        let now = at(2026, 12, 17, 10, 0)
        let box = InputBox([facts(), facts(), facts()], both)
        let center = FakeNotificationCenter()
        // Today's summary (08:00) was delivered with count 3.
        let deliveredToday = plan(box.issues, now: at(2026, 12, 17, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        #expect(deliveredToday.count == 1)
        await center.seedDelivered(deliveredToday)
        let scheduler = makeScheduler(center, box, now: now)
        await scheduler.recalculateAndWait()
        let before = await center.addedIDs.count

        box.issues = [facts(), facts()]
        await scheduler.recalculateAndWait()

        let added = Array(await center.addedIDs.dropFirst(before))
        #expect(added.count == 7)
        #expect(!added.contains(summaryID(dec17)))
        #expect(await center.addedWhileDeliveredIDs.isEmpty)
        #expect(await center.removedDeliveredIDs.isEmpty)
        #expect(await center.delivered().map(\.id) == [summaryID(dec17)])
    }

    @Test func clockGoingBackNeverReAddsADeliveredSummary() async {
        let box = InputBox([facts(), facts()], both)
        let center = FakeNotificationCenter()
        await center.seedDelivered(plan(box.issues, now: at(2026, 12, 16, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 })
        // The clock reads 06:00 on the 17th although the 17th's summary was delivered.
        let scheduler = makeScheduler(center, box, now: at(2026, 12, 17, 6, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.addedWhileDeliveredIDs.isEmpty)
        #expect(!(await center.addedIDs.contains(summaryID(dec17))))
        #expect(await center.delivered().map(\.id) == [summaryID(dec17)])
    }

    @Test func clockGoingBackWithACountChangeKeepsTheDeliveredSummary() async {
        let box = InputBox([facts(), facts()], both)
        let center = FakeNotificationCenter()
        await center.seedDelivered(plan(box.issues, now: at(2026, 12, 16, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 })
        let scheduler = makeScheduler(center, box, now: at(2026, 12, 17, 6, 0))
        await scheduler.recalculateAndWait()

        box.issues = [facts()]
        await scheduler.recalculateAndWait()

        #expect(await center.addedWhileDeliveredIDs.isEmpty)
        #expect(await center.delivered().map(\.id) == [summaryID(dec17)])
    }

    @Test func skippedDeliveredIDIsNotTreatedAsADroppedAdd() async {
        let center = FakeNotificationCenter()
        await center.seedDelivered(plan([facts()], now: at(2026, 12, 16, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 })
        let scheduler = makeScheduler(center, InputBox([facts()], both),
                                      now: at(2026, 12, 17, 6, 0))

        await scheduler.recalculateAndWait()

        // Skipped, not attempted: no add, no retry, and the other days are scheduled.
        #expect(!(await center.addedIDs.contains(summaryID(dec17))))
        #expect(await center.addedIDs.count == 6)
        #expect(await center.pendingSorted().count == 6)
    }

    @Test func deliveredSummaryMoreThanADayOldIsWithdrawnWhenNoneReplacesIt() async {
        let old = plan([facts()], now: at(2026, 12, 16, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        let center = FakeNotificationCenter()
        await center.seedDelivered(old)
        // Count dropped to 0: the planner emits no summaries any more.
        let scheduler = makeScheduler(center, InputBox([facts(UUID(), .done)], both),
                                      now: at(2026, 12, 19, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [summaryID(dec17)])
    }

    @Test func newerDeliveredSummaryWithdrawsTheOlderOne() async {
        let seeded = plan([facts()], now: at(2026, 12, 16, 7, 0)).map(\.stored)
        let yesterday = seeded.filter { $0.fireDay == dec17 }
        let today = seeded.filter { $0.fireDay == dec18 }
        let center = FakeNotificationCenter()
        await center.seedDelivered(yesterday + today)
        let scheduler = makeScheduler(center, InputBox([facts()], both),
                                      now: at(2026, 12, 18, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [summaryID(dec17)])
        #expect(await center.delivered().map(\.id) == [summaryID(dec18)])
    }

    @Test func lastDeliveredSummaryStaysUntilANewOneArrives() async {
        let yesterday = plan([facts()], now: at(2026, 12, 16, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        let center = FakeNotificationCenter()
        await center.seedDelivered(yesterday)
        let scheduler = makeScheduler(center, InputBox([facts()], both),
                                      now: at(2026, 12, 18, 6, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs.isEmpty)
    }

    @Test func legacySummaryPendingAndDeliveredAreRemoved() async {
        let legacy = StoredNotice(id: NotificationPlanner.legacySummaryID, kind: .summary,
                                  issueID: nil, dueDay: nil, count: 3, fireDay: nil, fingerprint: "old")
        let center = FakeNotificationCenter()
        await center.seedPending([legacy])
        await center.seedDelivered([legacy])
        let scheduler = makeScheduler(center, InputBox([facts()], both),
                                      now: at(2026, 12, 17, 10, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedPendingIDs == ["orbit.summary"])
        #expect(await center.removedDeliveredIDs == ["orbit.summary"])
        #expect(!(await center.pendingSorted().contains { $0.id == "orbit.summary" }))
    }

    @Test func pendingSummaryOfAPastDayIsRemoved() async {
        let old = plan([facts()], now: at(2026, 12, 15, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        let center = FakeNotificationCenter()
        await center.seedPending(old)
        let scheduler = makeScheduler(center, InputBox([facts()], both),
                                      now: at(2026, 12, 18, 10, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedPendingIDs == [summaryID(dec17)])
    }

    @Test func toggleOffRemovesPendingAndDelivered() async {
        let now = at(2026, 12, 17, 10, 0)
        let id = UUID()
        let issues = [facts(id, due: dec19)]
        let box = InputBox(issues, both)
        let center = FakeNotificationCenter()
        let scheduler = makeScheduler(center, box, now: now)
        await scheduler.recalculateAndWait()
        let dueStored = plan(issues, now: now).filter { $0.kind != .summary }.map(\.stored)
        await center.seedDelivered(dueStored)

        box.toggles = NotificationToggles(summary: true, due: false)
        await scheduler.recalculateAndWait()

        let expected = Set([dueID(id, "tomorrow"), dueID(id, "today")])
        #expect(Set(await center.removedPendingIDs) == expected)
        #expect(Set(await center.removedDeliveredIDs) == expected)
        #expect(await center.pendingSorted().map(\.id) == (18...24).map { "orbit.summary.2026-12-\($0)" })
    }

    @Test func unauthorizedAddsNothingButStillRemoves() async {
        let id = UUID()
        let seeded = plan([facts(id, due: dec19)], now: at(2026, 12, 17, 7, 0))
            .filter { $0.kind != .summary }.map(\.stored)
        let center = FakeNotificationCenter()
        await center.setAuth(.denied)
        await center.seedPending(seeded)
        let scheduler = makeScheduler(center, InputBox([facts(id, .done, due: dec19)], both),
                                      now: at(2026, 12, 17, 10, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.addedIDs.isEmpty)
        #expect(Set(await center.removedPendingIDs)
                == [dueID(id, "tomorrow"), dueID(id, "today")])
        #expect(await center.pendingSorted().isEmpty)
    }

    @Test func deliveredNoLongerTrueIsWithdrawn() async {
        let id = UUID()
        let issue = facts(id, due: dec18)
        let delivered = plan([issue], now: at(2026, 12, 16, 10, 0))
            .filter { $0.kind != .summary }.map(\.stored)
        #expect(delivered.count == 2)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        let scheduler = makeScheduler(center, InputBox([issue], both),
                                      now: at(2026, 12, 18, 9, 0))

        await scheduler.recalculateAndWait()

        // "Vence mañana" is stale once its day has come; "Vence hoy" is true.
        #expect(await center.removedDeliveredIDs == [dueID(id, "tomorrow")])
    }

    @Test func deliveredSummaryWithDifferentCountIsKept() async {
        let three = [facts(), facts(), facts()]
        let delivered = plan(three, now: at(2026, 12, 17, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        #expect(delivered.first?.count == 3)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        let scheduler = makeScheduler(center, InputBox([facts(), facts()], both),
                                      now: at(2026, 12, 17, 10, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs.isEmpty)
    }

    @Test func deliveredSummaryIsWithdrawnWhenToggledOff() async {
        let delivered = plan([facts(), facts()], now: at(2026, 12, 17, 7, 0)).map(\.stored)
            .filter { $0.fireDay == dec17 }
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        await center.seedPending(plan([facts(), facts()], now: at(2026, 12, 17, 7, 0)).map(\.stored))
        let off = NotificationToggles(summary: false, due: true)
        let scheduler = makeScheduler(center, InputBox([facts()], off),
                                      now: at(2026, 12, 17, 10, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [summaryID(dec17)])
        #expect(await center.pendingSorted().filter { $0.kind == .summary }.isEmpty)
    }

    @Test func deliveredReminderForClosedTicketIsWithdrawn() async {
        let id = UUID()
        let delivered = plan([facts(id, due: dec18)], now: at(2026, 12, 16, 10, 0))
            .filter { $0.kind == .dueTomorrow }.map(\.stored)
        #expect(delivered.count == 1)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        let scheduler = makeScheduler(center, InputBox([facts(id, .done, due: dec18)], both),
                                      now: at(2026, 12, 17, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [dueID(id, "tomorrow")])
    }

    @Test func deliveredReminderWithChangedDueDateIsWithdrawn() async {
        let id = UUID()
        let delivered = plan([facts(id, due: dec18)], now: at(2026, 12, 16, 10, 0))
            .filter { $0.kind == .dueTomorrow }.map(\.stored)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        let scheduler = makeScheduler(center, InputBox([facts(id, due: dec19)], both),
                                      now: at(2026, 12, 17, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [dueID(id, "tomorrow")])
    }

    @Test func redatedDeliveredTodayReminderIsWithdrawnAndReAddedInOnePass() async {
        let id = UUID()
        let delivered = plan([facts(id, due: dec18)], now: at(2026, 12, 16, 10, 0))
            .filter { $0.kind == .dueToday }.map(\.stored)
        #expect(delivered.count == 1)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        let scheduler = makeScheduler(center, InputBox([facts(id, due: dec19)], both),
                                      now: at(2026, 12, 18, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [dueID(id, "today")])
        #expect(await center.addedIDs.contains(dueID(id, "today")))
        #expect(await center.addedWhileDeliveredIDs.isEmpty)
        #expect(await center.delivered().isEmpty)
        #expect(await center.pendingSorted().map(\.id).contains(dueID(id, "today")))
    }

    @Test func redatedDeliveredReminderWithPastNewMomentIsOnlyWithdrawn() async {
        let id = UUID()
        let delivered = plan([facts(id, due: dec18)], now: at(2026, 12, 16, 10, 0))
            .filter { $0.kind == .dueToday }.map(\.stored)
        let center = FakeNotificationCenter()
        await center.seedDelivered(delivered)
        // New due day is yesterday (Dec 17), so its reminder moment has already passed: the planner schedules nothing for it.
        let scheduler = makeScheduler(center, InputBox([facts(id, due: dec18.adding(days: -1, calendar: cal))], both),
                                      now: at(2026, 12, 18, 9, 0))

        await scheduler.recalculateAndWait()

        #expect(await center.removedDeliveredIDs == [dueID(id, "today")])
        #expect(!(await center.addedIDs.contains(dueID(id, "today"))))
        #expect(await center.delivered().isEmpty)
    }

    @Test func overlappingRequestsEndOnNewestPlan() async {
        let now = at(2026, 12, 17, 10, 0)
        let id = UUID()
        let box = InputBox([facts(id, title: "First", due: dec19)], both)
        let center = FakeNotificationCenter()
        await center.setAddDelay(.milliseconds(50))
        let scheduler = makeScheduler(center, box, now: now)

        scheduler.requestRecalculation()
        await Task.yield()
        box.issues = [facts(id, title: "Second", due: dec19), facts()]
        scheduler.requestRecalculation()
        await scheduler.recalculateAndWait()

        let expected = plan(box.issues, now: now).map(\.stored).sorted { $0.id < $1.id }
        #expect(await center.pendingSorted() == expected)
    }

    @Test func droppedAddDoesNotBlockNextRun() async {
        let now = at(2026, 12, 17, 10, 0)
        let center = FakeNotificationCenter()
        await center.setDropAdds(for: [summaryID(dec18)])
        let scheduler = makeScheduler(center, InputBox([facts()], both), now: now)

        await scheduler.recalculateAndWait()
        #expect(await center.addedIDs.count == 7)
        #expect(await center.pendingSorted().count == 6)

        await scheduler.recalculateAndWait()
        // Only the dropped one is retried.
        #expect(await center.addedIDs.suffix(1) == [summaryID(dec18)])
        #expect(await center.addedIDs.count == 8)
    }

    @Test func calendarIsReadAfreshOnEveryPass() async {
        // 10:00 UTC is 07:00 in Buenos Aires: the "tomorrow" reminder (8:00 on
        // Dec 18) is still ahead there, but already behind in UTC.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 0))!
        let id = UUID()
        let tomorrowID = dueID(id, "tomorrow")
        let center = FakeNotificationCenter()
        var zone = utc
        let scheduler = NotificationScheduler(
            center: center,
            input: { NotificationInput(issues: [self.facts(id, due: self.dec19)], toggles: self.both) },
            now: { now },
            calendar: { zone }
        )

        await scheduler.recalculateAndWait()
        #expect(await center.pendingSorted().map(\.id).contains(tomorrowID) == false)

        zone = cal   // the user crossed into Buenos Aires
        await scheduler.recalculateAndWait()
        #expect(await center.pendingSorted().map(\.id).contains(tomorrowID))
    }

    @Test func nilInputSkipsThePassAndLeavesNoticesAlone() async {
        // The coordinator returns nil when it could not read the tickets.
        let center = FakeNotificationCenter()
        let existing = plan([facts()], now: at(2026, 12, 17, 10, 0)).map(\.stored)
        await center.seedPending(existing)
        let scheduler = NotificationScheduler(center: center, input: { nil }, calendar: { [cal] in cal })

        await scheduler.recalculateAndWait()

        #expect(await center.removedPendingIDs.isEmpty)
        #expect(await center.removedDeliveredIDs.isEmpty)
        #expect(await center.addedIDs.isEmpty)
        #expect(await center.pendingSorted() == existing)
    }

    @Test func noCenterIsANoOp() async {
        let scheduler = NotificationScheduler(
            center: nil,
            input: { NotificationInput(issues: [], toggles: NotificationToggles(summary: true, due: true)) }
        )
        await scheduler.recalculateAndWait()
        #expect(!scheduler.hasCenter)
    }
}
