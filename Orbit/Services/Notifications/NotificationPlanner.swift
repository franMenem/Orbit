import Foundation

/// Decides which notices should exist right now. Pure: no I/O, no clock.
nonisolated enum NotificationPlanner {
    static let hour = 8
    static let minute = 0
    static let maxPending = 60
    /// How many days of summaries are scheduled ahead.
    static let summaryDays = 7

    /// Id of the summary that fires on `day`.
    static func summaryID(for day: DayStamp) -> String { "orbit.summary.\(day.string)" }

    /// The id the single repeating summary used before per-day summaries.
    static let legacySummaryID = "orbit.summary"

    static func plan(issues: [IssueFacts], now: Date, calendar: Calendar,
                     toggles: NotificationToggles) -> [PlannedNotice] {
        var notices: [PlannedNotice] = []

        if toggles.summary {
            let count = issues.filter { $0.status == .todo || $0.status == .inProgress }.count
            if count > 0 {
                // One summary per day, each with its own id, so re-adding after a
                // count change never replaces the one already delivered today.
                let today = DayStamp(now, calendar: calendar)
                let body = count == 1 ? "Tenés 1 ticket por hacer" : "Tenés \(count) tickets por hacer"
                var offset = 0
                while notices.count < summaryDays, offset <= summaryDays {
                    let day = today.adding(days: offset, calendar: calendar)
                    offset += 1
                    guard let moment = day.date(hour: hour, minute: minute, calendar: calendar),
                          moment > now
                    else { continue }
                    notices.append(PlannedNotice(
                        id: summaryID(for: day),
                        kind: .summary,
                        title: "Orbit",
                        body: body,
                        fire: .once(day, hour: hour, minute: minute),
                        issueID: nil, dueDay: nil, count: count
                    ))
                }
            }
        }

        var reminders: [PlannedNotice] = []
        if toggles.due {
            for issue in issues where !issue.status.isClosed {
                guard let dueDay = issue.dueDay else { continue }
                let body = dueBody(for: issue, dueDay: dueDay, calendar: calendar)
                let candidates: [(NoticeKind, String, String, DayStamp)] = [
                    (.dueTomorrow, "tomorrow", "Vence mañana", dueDay.adding(days: -1, calendar: calendar)),
                    (.dueToday, "today", "Vence hoy", dueDay),
                ]
                for (kind, suffix, title, fireDay) in candidates {
                    guard let moment = fireDay.date(hour: hour, minute: minute, calendar: calendar),
                          moment > now
                    else { continue }
                    reminders.append(PlannedNotice(
                        id: "orbit.due.\(issue.id.uuidString).\(suffix)",
                        kind: kind,
                        title: title,
                        body: body,
                        fire: .once(fireDay, hour: hour, minute: minute),
                        issueID: issue.id, dueDay: dueDay, count: nil
                    ))
                }
            }
        }

        reminders.sort { lhs, rhs in
            if case let .once(l, _, _) = lhs.fire, case let .once(r, _, _) = rhs.fire, l != r {
                return l < r
            }
            return lhs.id < rhs.id
        }

        let room = max(0, maxPending - notices.count)
        return notices + reminders.prefix(room)
    }

    private static func dueBody(for issue: IssueFacts, dueDay: DayStamp, calendar: Calendar) -> String {
        var style = Date.FormatStyle.dateTime
            .weekday(.abbreviated).day().month(.abbreviated)
            .locale(Locale(identifier: "es"))
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        let noon = dueDay.date(hour: 12, minute: 0, calendar: calendar) ?? Date()
        let title = issue.title.isEmpty ? "Sin título" : issue.title
        let parts = (issue.code.isEmpty ? [] : [issue.code]) + [title, noon.formatted(style)]
        return parts.joined(separator: " · ")
    }
}

nonisolated extension NotificationPlanner {
    /// Whether what a stored notice says (pending or delivered) is still true now.
    /// Compares by local calendar day, never by instant.
    static func isStillTrue(_ notice: StoredNotice, issues: [IssueFacts], now: Date,
                            calendar: Calendar, toggles: NotificationToggles) -> Bool {
        switch notice.kind {
        case .summary:
            // Each summary belongs to its own day. One without a day is the
            // legacy repeating summary, which is never true.
            guard toggles.summary, let fireDay = notice.fireDay else { return false }
            return fireDay >= DayStamp(now, calendar: calendar)

        case .dueTomorrow, .dueToday:
            guard toggles.due,
                  let issueID = notice.issueID,
                  let storedDay = notice.dueDay,
                  let issue = issues.first(where: { $0.id == issueID }),
                  !issue.status.isClosed,
                  issue.dueDay == storedDay
            else { return false }
            let today = DayStamp(now, calendar: calendar)
            return notice.kind == .dueTomorrow ? today < storedDay : today <= storedDay
        }
    }

    /// Whether the notice's firing moment (its day at 8:00) has already come.
    /// False for a notice without a day (the legacy summary).
    static func hasPassed(_ notice: StoredNotice, now: Date, calendar: Calendar) -> Bool {
        guard let fireDay = notice.fireDay,
              let moment = fireDay.date(hour: hour, minute: minute, calendar: calendar)
        else { return false }
        return moment <= now
    }
}
