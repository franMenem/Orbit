import Foundation

// Value types for the notification planner. They are `nonisolated` on purpose:
// the scheduler (an actor) and the notification-center delegate (nonisolated
// callbacks) both use them, and the project defaults to MainActor isolation.

/// A calendar day in the user's local calendar, independent of any instant.
nonisolated struct DayStamp: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The local day that contains `date`.
    init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// Parses `"2026-12-19"`.
    init?(string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d)
        else { return nil }
        self.init(year: y, month: m, day: d)
    }

    var string: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    func adding(days: Int, calendar: Calendar) -> DayStamp {
        guard let noon = date(hour: 12, minute: 0, calendar: calendar),
              let shifted = calendar.date(byAdding: .day, value: days, to: noon)
        else { return self }
        return DayStamp(shifted, calendar: calendar)
    }

    /// The instant at `hour:minute` on this day in `calendar`.
    func date(hour: Int, minute: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))
    }

    static func < (lhs: DayStamp, rhs: DayStamp) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// The only facts about an issue the planner needs.
nonisolated struct IssueFacts: Equatable, Sendable {
    let id: UUID
    let code: String
    let title: String
    let status: IssueStatus
    let dueDay: DayStamp?
}

nonisolated enum NoticeKind: String, Sendable {
    case summary
    case dueTomorrow
    case dueToday
}

nonisolated enum FireTime: Equatable, Sendable {
    case daily(hour: Int, minute: Int)
    case once(DayStamp, hour: Int, minute: Int)
}

nonisolated struct NotificationToggles: Equatable, Sendable {
    var summary: Bool
    var due: Bool
}

nonisolated struct PlannedNotice: Equatable, Sendable {
    let id: String
    let kind: NoticeKind
    let title: String
    let body: String
    let fire: FireTime
    let issueID: UUID?
    let dueDay: DayStamp?
    let count: Int?

    private var fireDescription: String {
        switch fire {
        case let .daily(hour, minute):
            String(format: "daily-%02d:%02d", hour, minute)
        case let .once(day, hour, minute):
            String(format: "%@T%02d:%02d", day.string, hour, minute)
        }
    }

    /// Changes whenever the visible text or the firing moment changes.
    var fingerprint: String {
        "\(title)|\(body)|" + fireDescription
    }

    var stored: StoredNotice {
        let fireDay: DayStamp?
        if case let .once(day, _, _) = fire { fireDay = day } else { fireDay = nil }
        return StoredNotice(
            id: id, kind: kind, issueID: issueID, dueDay: dueDay,
            count: count, fireDay: fireDay, fingerprint: fingerprint
        )
    }
}

/// What gets persisted in a notification's `userInfo`, so a pending or
/// delivered notification can be compared with the current plan.
nonisolated struct StoredNotice: Equatable, Sendable {
    let id: String
    let kind: NoticeKind
    let issueID: UUID?
    let dueDay: DayStamp?
    let count: Int?
    let fireDay: DayStamp?      // nil only for the legacy summary
    let fingerprint: String

    init(id: String, kind: NoticeKind, issueID: UUID?, dueDay: DayStamp?,
         count: Int?, fireDay: DayStamp?, fingerprint: String) {
        self.id = id
        self.kind = kind
        self.issueID = issueID
        self.dueDay = dueDay
        self.count = count
        self.fireDay = fireDay
        self.fingerprint = fingerprint
    }

    init?(id: String, userInfo: [AnyHashable: Any]) {
        func value(_ key: String) -> String? { userInfo[key] as? String }
        guard let kindRaw = value("orbit.kind"), let kind = NoticeKind(rawValue: kindRaw),
              let fingerprint = value("orbit.fingerprint")
        else { return nil }
        self.init(
            id: id,
            kind: kind,
            issueID: value("orbit.issue").flatMap(UUID.init(uuidString:)),
            dueDay: value("orbit.dueDay").flatMap(DayStamp.init(string:)),
            count: value("orbit.count").flatMap { Int($0) },
            fireDay: value("orbit.fireDay").flatMap(DayStamp.init(string:)),
            fingerprint: fingerprint
        )
    }

    /// Every id Orbit owns starts with this; nothing else is ever touched.
    static let idPrefix = "orbit."

    /// Ids that carry Orbit's prefix but whose `userInfo` cannot be read back
    /// (an older format, a throwaway build). The scheduler could never see or
    /// remove them, so the system centre clears them. Ids without the prefix
    /// are never returned.
    static func unparseableOrbitIDs(in entries: [(id: String, userInfo: [AnyHashable: Any])]) -> [String] {
        entries
            .filter { $0.id.hasPrefix(idPrefix) && StoredNotice(id: $0.id, userInfo: $0.userInfo) == nil }
            .map(\.id)
    }

    var userInfo: [String: String] {
        var info = ["orbit.kind": kind.rawValue, "orbit.fingerprint": fingerprint]
        if let issueID { info["orbit.issue"] = issueID.uuidString }
        if let dueDay { info["orbit.dueDay"] = dueDay.string }
        if let count { info["orbit.count"] = String(count) }
        if let fireDay { info["orbit.fireDay"] = fireDay.string }
        return info
    }
}
