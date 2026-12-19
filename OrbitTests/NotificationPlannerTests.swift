import Foundation
import Testing
@testable import Orbit

struct NotificationPlannerTests {

    // MARK: - Helpers

    private static func makeCalendar(_ zone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        return cal
    }

    private let cal = makeCalendar("America/Argentina/Buenos_Aires")
    private let both = NotificationToggles(summary: true, due: true)

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func issue(_ status: IssueStatus = .todo, code: String = "ORB-1",
                       title: String = "Task", due: DayStamp? = nil,
                       id: UUID = UUID()) -> IssueFacts {
        IssueFacts(id: id, code: code, title: title, status: status, dueDay: due)
    }

    private func plan(_ issues: [IssueFacts], now: Date? = nil,
                      toggles: NotificationToggles? = nil,
                      calendar: Calendar? = nil) -> [PlannedNotice] {
        NotificationPlanner.plan(issues: issues, now: now ?? at(2026, 12, 17, 10, 0),
                                 calendar: calendar ?? cal, toggles: toggles ?? both)
    }

    private let dec18 = DayStamp(year: 2026, month: 12, day: 18)
    private let dec19 = DayStamp(year: 2026, month: 12, day: 19)

    // MARK: - Summary

    @Test func summaryCountsTodoAndInProgressOnly() {
        let issues = [issue(.backlog), issue(.todo), issue(.todo), issue(.inProgress),
                      issue(.done), issue(.cancelled)]
        let summary = plan(issues).first { $0.kind == .summary }
        #expect(summary?.count == 3)
        #expect(summary?.body == "Tenés 3 tickets por hacer")
        #expect(summary?.title == "Orbit")
        #expect(summary?.fire == .once(DayStamp(year: 2026, month: 12, day: 18), hour: 8, minute: 0))
        #expect(summary?.id == "orbit.summary.2026-12-18")
    }

    @Test func summaryPlansSevenDatedNoticesAfterNow() {
        let summaries = plan([issue(.todo)], now: at(2026, 12, 17, 7, 0)).filter { $0.kind == .summary }
        #expect(summaries.map(\.id) == (17...23).map { "orbit.summary.2026-12-\($0)" })
        #expect(summaries.allSatisfy { $0.count == 1 })
    }

    @Test func summaryHasNoNoticeForTodayOnceEightHasPassed() {
        let summaries = plan([issue(.todo)], now: at(2026, 12, 17, 8, 0)).filter { $0.kind == .summary }
        #expect(summaries.count == 7)
        #expect(summaries.first?.id == "orbit.summary.2026-12-18")
        #expect(summaries.last?.id == "orbit.summary.2026-12-24")
    }

    @Test func summaryStoredRoundTripsItsDay() throws {
        let notice = try #require(plan([issue(.todo)]).first)
        let parsed = try #require(StoredNotice(id: notice.id, userInfo: notice.stored.userInfo))
        #expect(parsed.fireDay == DayStamp(year: 2026, month: 12, day: 18))
        #expect(parsed.kind == .summary)
    }

    @Test func summarySingular() {
        #expect(plan([issue(.todo)]).first?.body == "Tenés 1 ticket por hacer")
    }

    @Test func noSummaryWhenZero() {
        let result = plan([issue(.backlog), issue(.done)])
        #expect(!result.contains { $0.kind == .summary })
    }

    @Test func summaryOffByToggle() {
        let result = plan([issue(.todo, due: dec19)],
                          toggles: NotificationToggles(summary: false, due: true))
        #expect(!result.contains { $0.kind == .summary })
        #expect(result.count == 2)
    }

    // MARK: - Due reminders

    @Test func dueProducesTomorrowAndToday() {
        let facts = issue(due: dec19)
        let result = plan([facts]).filter { $0.kind != .summary }
        #expect(result.count == 2)
        let tomorrow = result[0], today = result[1]
        #expect(tomorrow.title == "Vence mañana")
        #expect(tomorrow.fire == .once(DayStamp(year: 2026, month: 12, day: 18), hour: 8, minute: 0))
        #expect(tomorrow.id == "orbit.due.\(facts.id.uuidString).tomorrow")
        #expect(today.title == "Vence hoy")
        #expect(today.fire == .once(dec19, hour: 8, minute: 0))
        #expect(today.id == "orbit.due.\(facts.id.uuidString).today")
        #expect(tomorrow.dueDay == dec19)
        #expect(today.dueDay == dec19)
    }

    @Test func dueIncludesBacklog() {
        let result = plan([issue(.backlog, due: dec19)])
        #expect(result.filter { $0.kind != .summary }.count == 2)
    }

    @Test func dueSkipsDoneAndCancelled() {
        #expect(plan([issue(.done, due: dec19), issue(.cancelled, due: dec19)]).isEmpty)
    }

    @Test func dueOffByToggle() {
        let result = plan([issue(.backlog, due: dec19)],
                          toggles: NotificationToggles(summary: true, due: false))
        #expect(result.isEmpty)
    }

    @Test func pastMomentsAreNotPlanned() {
        let facts = issue(.backlog, due: dec19)
        let late = plan([facts], now: at(2026, 12, 18, 8, 1))
        #expect(late.map(\.kind) == [.dueToday])
        let exact = plan([facts], now: at(2026, 12, 19, 8, 0))
        #expect(exact.isEmpty)
    }

    @Test func dueBodyFormat() {
        let result = plan([issue(.backlog, code: "ORB-3", title: "Arreglar login", due: dec19)])
        var style = Date.FormatStyle.dateTime
            .weekday(.abbreviated).day().month(.abbreviated)
            .locale(Locale(identifier: "es"))
        style.calendar = cal
        style.timeZone = cal.timeZone
        let expected = "ORB-3 · Arreglar login · " + at(2026, 12, 19, 12, 0).formatted(style)
        #expect(result.first?.body == expected)
        #expect(expected.lowercased().contains("sáb"))
    }

    @Test func dueBodyWithoutCodeOrTitle() {
        let noCode = plan([issue(.backlog, code: "", title: "Solo título", due: dec19)])
        #expect(noCode.first?.body.hasPrefix("Solo título · ") == true)
        let noTitle = plan([issue(.backlog, code: "ORB-9", title: "", due: dec19)])
        #expect(noTitle.first?.body.hasPrefix("ORB-9 · Sin título · ") == true)
        let neither = plan([issue(.backlog, code: "", title: "", due: dec19)])
        #expect(neither.first?.body.hasPrefix("Sin título · ") == true)
    }

    @Test func lateEveningDueDateStaysOnItsDay() {
        #expect(DayStamp(at(2026, 12, 19, 23, 30), calendar: cal) == dec19)
    }

    // MARK: - Cap

    @Test func capKeepsSummariesAndNearest() {
        let issues = (0..<40).map { i in
            issue(.todo, code: "ORB-\(i)",
                  due: DayStamp(year: 2027, month: 1, day: 1).adding(days: i, calendar: cal))
        }
        let result = plan(issues)
        #expect(result.count == NotificationPlanner.maxPending)
        #expect(result.filter { $0.kind == .summary }.count == NotificationPlanner.summaryDays)

        let all = plan(issues).filter { $0.kind != .summary }
        func fireDay(_ n: PlannedNotice) -> DayStamp {
            guard case let .once(d, _, _) = n.fire else { fatalError() }
            return d
        }
        // Rebuild the uncapped list to compare against: every reminder, earliest first.
        let uncapped = issues.flatMap { facts -> [DayStamp] in
            [facts.dueDay!.adding(days: -1, calendar: cal), facts.dueDay!]
        }.sorted()
        #expect(all.map(fireDay) == Array(uncapped.prefix(NotificationPlanner.maxPending - NotificationPlanner.summaryDays)))
    }

    @Test func fireComponentsSurviveDST() {
        let ny = Self.makeCalendar("America/New_York")
        let march = DayStamp(year: 2026, month: 3, day: 8) // spring-forward day
        let now = ny.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10))!
        let result = plan([issue(.backlog, due: march)], now: now, calendar: ny)
        let today = result.first { $0.kind == .dueToday }
        #expect(today?.fire == .once(march, hour: 8, minute: 0))
    }

    // MARK: - Fingerprint and storage

    @Test func fingerprintChangesWithTextOrMoment() {
        let id = UUID()
        func first(_ title: String, _ due: DayStamp) -> String {
            plan([issue(.backlog, title: title, due: due, id: id)]).first!.fingerprint
        }
        let base = first("A", dec19)
        #expect(first("A", dec19) == base)
        #expect(first("B", dec19) != base)
        #expect(first("A", DayStamp(year: 2026, month: 12, day: 20)) != base)
    }

    @Test func storedRoundTrip() {
        let result = plan([issue(.todo, due: dec19)])
        #expect(result.count == 9)
        for n in result {
            #expect(StoredNotice(id: n.id, userInfo: n.stored.userInfo) == n.stored)
        }
    }

    @Test func dayStampStringRoundTrip() {
        #expect(DayStamp(string: "2026-12-19") == dec19)
        #expect(dec19.string == "2026-12-19")
        #expect(DayStamp(string: "nope") == nil)
    }

    // MARK: - Truth rules for stored notices

    private func stored(_ kind: NoticeKind, issue: IssueFacts? = nil, dueDay: DayStamp? = nil,
                        count: Int? = nil, fireDay: DayStamp? = nil) -> StoredNotice {
        StoredNotice(id: "n", kind: kind, issueID: issue?.id, dueDay: dueDay,
                     count: count, fireDay: fireDay, fingerprint: "f")
    }

    private func stillTrue(_ notice: StoredNotice, _ issues: [IssueFacts], now: Date? = nil,
                           toggles: NotificationToggles? = nil) -> Bool {
        NotificationPlanner.isStillTrue(notice, issues: issues, now: now ?? at(2026, 12, 17, 10, 0),
                                        calendar: cal, toggles: toggles ?? both)
    }

    private let dec17 = DayStamp(year: 2026, month: 12, day: 17)

    @Test func summaryStaysTrueWhenTheCountChanges() {
        let notice = stored(.summary, count: 3, fireDay: dec17)
        #expect(stillTrue(notice, [issue(.todo), issue(.todo), issue(.inProgress)]))
        #expect(stillTrue(notice, [issue(.todo), issue(.inProgress)]))
        #expect(stillTrue(notice, [issue(.backlog), issue(.done)]))
    }

    @Test func summaryFalseOnceItsDayIsOverOrWithoutADay() {
        let notice = stored(.summary, count: 3, fireDay: dec17)
        #expect(stillTrue(notice, [issue()], now: at(2026, 12, 17, 23, 59)))
        #expect(!stillTrue(notice, [issue()], now: at(2026, 12, 18, 0, 0)))
        #expect(!stillTrue(stored(.summary, count: 3), [issue()]))   // legacy
    }

    @Test func toggleOffMakesItsKindFalse() {
        let facts = issue(.todo, due: dec19)
        let summary = stored(.summary, count: 1, fireDay: dec17)
        let due = stored(.dueToday, issue: facts, dueDay: dec19)
        #expect(stillTrue(summary, [facts]))
        #expect(!stillTrue(summary, [facts], toggles: NotificationToggles(summary: false, due: true)))
        #expect(stillTrue(summary, [facts], toggles: NotificationToggles(summary: true, due: false)))
        #expect(stillTrue(due, [facts]))
        #expect(!stillTrue(due, [facts], toggles: NotificationToggles(summary: true, due: false)))
        #expect(stillTrue(due, [facts], toggles: NotificationToggles(summary: false, due: true)))
        let tomorrow = stored(.dueTomorrow, issue: facts, dueDay: dec19)
        #expect(!stillTrue(tomorrow, [facts], toggles: NotificationToggles(summary: true, due: false)))
    }

    @Test func dueFalseWhenIssueGoneDoneOrCancelled() {
        let id = UUID()
        let notice = stored(.dueToday, issue: issue(id: id), dueDay: dec19)
        #expect(!stillTrue(notice, []))
        #expect(!stillTrue(notice, [issue(.done, due: dec19, id: id)]))
        #expect(!stillTrue(notice, [issue(.cancelled, due: dec19, id: id)]))
        #expect(stillTrue(notice, [issue(.todo, due: dec19, id: id)]))
        #expect(stillTrue(notice, [issue(.backlog, due: dec19, id: id)]))
    }

    @Test func dueFalseWhenDateMovedOrCleared() {
        let id = UUID()
        let notice = stored(.dueToday, issue: issue(id: id), dueDay: dec19)
        #expect(!stillTrue(notice, [issue(due: DayStamp(year: 2026, month: 12, day: 22), id: id)]))
        #expect(!stillTrue(notice, [issue(due: nil, id: id)]))
        #expect(stillTrue(notice, [issue(due: dec19, id: id)]))
    }

    @Test func tomorrowFalseOnceDueDayArrives() {
        let facts = issue(due: dec19)
        let notice = stored(.dueTomorrow, issue: facts, dueDay: dec19,
                            fireDay: dec18)
        #expect(stillTrue(notice, [facts], now: at(2026, 12, 18, 8, 0)))
        #expect(stillTrue(notice, [facts], now: at(2026, 12, 18, 23, 59)))
        #expect(!stillTrue(notice, [facts], now: at(2026, 12, 19, 0, 0)))
    }

    @Test func todayFalseOnceDayIsOver() {
        let facts = issue(due: dec19)
        let notice = stored(.dueToday, issue: facts, dueDay: dec19, fireDay: dec19)
        #expect(stillTrue(notice, [facts], now: at(2026, 12, 19, 23, 59)))
        #expect(!stillTrue(notice, [facts], now: at(2026, 12, 20, 0, 0)))
    }

    @Test func hasPassedUsesFireDayAtEight() {
        let notice = stored(.dueTomorrow, dueDay: dec19, fireDay: dec18)
        #expect(!NotificationPlanner.hasPassed(notice, now: at(2026, 12, 18, 7, 59), calendar: cal))
        #expect(NotificationPlanner.hasPassed(notice, now: at(2026, 12, 18, 8, 0), calendar: cal))
        let summary = stored(.summary, count: 3)   // legacy: no day
        #expect(!NotificationPlanner.hasPassed(summary, now: at(2030, 1, 1, 12, 0), calendar: cal))
        let dated = stored(.summary, count: 3, fireDay: dec18)
        #expect(NotificationPlanner.hasPassed(dated, now: at(2026, 12, 18, 8, 0), calendar: cal))
    }
}
