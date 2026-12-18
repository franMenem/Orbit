import Foundation

// Pure grouping and text logic behind the due-date Inbox. Everything is
// `nonisolated` (the project defaults to MainActor) except the one function
// that reads a SwiftData model.

nonisolated enum DueBucket: Int, CaseIterable, Comparable, Sendable {
    case overdue, today, tomorrow, nextSevenDays, later

    static func < (lhs: DueBucket, rhs: DueBucket) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .overdue:       "Vencidos"
        case .today:         "Hoy"
        case .tomorrow:      "Mañana"
        case .nextSevenDays: "Próximos 7 días"
        case .later:         "Más adelante"
        }
    }
}

nonisolated struct DueSoonItem: Equatable, Sendable {
    let issueID: UUID
    let code: String
    let dueDay: DayStamp
}

extension DueSoonItem {
    /// The item for an open, dated issue that the notifications also see
    /// (live workspace → live project → live issue); nil otherwise.
    @MainActor
    static func from(_ issue: Issue, calendar: Calendar) -> DueSoonItem? {
        guard issue.isLive,
              let project = issue.project, project.isLive,
              let workspace = project.workspace, workspace.isLive,
              issue.status != .done, issue.status != .cancelled,
              let due = issue.dueDate
        else { return nil }
        return DueSoonItem(issueID: issue.id, code: issue.code,
                           dueDay: DayStamp(due, calendar: calendar))
    }
}

nonisolated struct DueSoonSection: Equatable, Sendable {
    let bucket: DueBucket
    let items: [DueSoonItem]
}

nonisolated enum DueSoon {
    private static let weekdays = ["dom", "lun", "mar", "mié", "jue", "vie", "sáb"]
    private static let months = ["ene", "feb", "mar", "abr", "may", "jun",
                                 "jul", "ago", "sep", "oct", "nov", "dic"]

    /// Whole calendar days from `today` to `dueDay`, counted between noons so
    /// daylight-saving changes cannot shift the result.
    private static func daysFromToday(_ dueDay: DayStamp, today: DayStamp, calendar: Calendar) -> Int {
        guard let from = today.date(hour: 12, minute: 0, calendar: calendar),
              let to = dueDay.date(hour: 12, minute: 0, calendar: calendar)
        else { return 0 }
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }

    static func bucket(for dueDay: DayStamp, today: DayStamp, calendar: Calendar) -> DueBucket {
        switch daysFromToday(dueDay, today: today, calendar: calendar) {
        case ..<0: .overdue
        case 0:    .today
        case 1:    .tomorrow
        case 2...6: .nextSevenDays
        default:   .later
        }
    }

    /// Keeps the first item of each issue, in the order received.
    static func unique(_ items: [DueSoonItem]) -> [DueSoonItem] {
        var seen = Set<UUID>()
        return items.filter { seen.insert($0.issueID).inserted }
    }

    static func sections(_ items: [DueSoonItem], today: DayStamp, calendar: Calendar) -> [DueSoonSection] {
        let grouped = Dictionary(grouping: unique(items)) {
            bucket(for: $0.dueDay, today: today, calendar: calendar)
        }
        return DueBucket.allCases.compactMap { bucket in
            guard let group = grouped[bucket], !group.isEmpty else { return nil }
            return DueSoonSection(bucket: bucket, items: group.sorted(by: isOrderedBefore))
        }
    }

    private static func isOrderedBefore(_ a: DueSoonItem, _ b: DueSoonItem) -> Bool {
        if a.dueDay != b.dueDay { return a.dueDay < b.dueDay }
        if a.code.isEmpty != b.code.isEmpty { return !a.code.isEmpty }
        return a.code.localizedStandardCompare(b.code) == .orderedAscending
    }

    static func badgeCount(_ items: [DueSoonItem], today: DayStamp, calendar: Calendar) -> Int {
        unique(items).filter { bucket(for: $0.dueDay, today: today, calendar: calendar) <= .tomorrow }.count
    }

    static func relativeText(for dueDay: DayStamp, today: DayStamp, calendar: Calendar) -> String {
        let days = daysFromToday(dueDay, today: today, calendar: calendar)
        switch days {
        case -1:    return "venció ayer"
        case ..<(-1): return "venció hace \(-days) días"
        case 0:     return "vence hoy"
        case 1:     return "vence mañana"
        case 2...6:
            let weekday = dueDay.date(hour: 12, minute: 0, calendar: calendar)
                .map { calendar.component(.weekday, from: $0) - 1 } ?? 0
            return "vence el \(weekdays[weekday]) \(dueDay.day)"
        default:
            return "vence el \(dueDay.day) \(months[dueDay.month - 1])"
        }
    }
}
