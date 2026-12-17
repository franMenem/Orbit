import Foundation

nonisolated enum NotificationAuthorization: Sendable {
    case authorized, denied, notDetermined
}

/// The slice of the system notification centre that Orbit uses. Only
/// notifications whose id starts with `orbit.` are ever visible through it.
nonisolated protocol NotificationCenterClient: Sendable {
    func authorization() async -> NotificationAuthorization
    func requestAuthorization() async -> Bool
    /// Only ids starting with `orbit.`.
    func pending() async -> [StoredNotice]
    /// Only ids starting with `orbit.`.
    func delivered() async -> [StoredNotice]
    /// Adding with an id that is already pending replaces it.
    func add(_ notice: PlannedNotice) async throws
    func removePending(ids: [String]) async
    func removeDelivered(ids: [String]) async
}

#if os(macOS)
import UserNotifications
import os

/// The real macOS notification centre. Everything whose id starts with
/// `orbit.` belongs to Orbit; nothing else is ever read, added or removed.
nonisolated struct SystemNotificationCenter: NotificationCenterClient {
    private static let log = Logger(subsystem: "com.fran.Orbit", category: "Notifications")

    init() {}

    private var center: UNUserNotificationCenter { .current() }

    func authorization() async -> NotificationAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: .authorized
        case .denied: .denied
        default: .notDetermined
        }
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func pending() async -> [StoredNotice] {
        let requests = await center.pendingNotificationRequests()
        let broken = StoredNotice.unparseableOrbitIDs(in: requests.map { ($0.identifier, $0.content.userInfo) })
        if !broken.isEmpty {
            Self.log.notice("Removing \(broken.count) unreadable pending notice(s)")
            center.removePendingNotificationRequests(withIdentifiers: broken)
        }
        return requests.compactMap { Self.stored(id: $0.identifier, userInfo: $0.content.userInfo) }
    }

    func delivered() async -> [StoredNotice] {
        let requests = await center.deliveredNotifications().map(\.request)
        let broken = StoredNotice.unparseableOrbitIDs(in: requests.map { ($0.identifier, $0.content.userInfo) })
        if !broken.isEmpty {
            Self.log.notice("Removing \(broken.count) unreadable delivered notice(s)")
            center.removeDeliveredNotifications(withIdentifiers: broken)
        }
        return requests.compactMap { Self.stored(id: $0.identifier, userInfo: $0.content.userInfo) }
    }

    func add(_ notice: PlannedNotice) async throws {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        content.userInfo = notice.stored.userInfo
        content.threadIdentifier = "orbit"

        // No timeZone and no calendar: the trigger follows the user's local time.
        var components = DateComponents()
        let repeats: Bool
        switch notice.fire {
        case let .daily(hour, minute):
            components.hour = hour
            components.minute = minute
            repeats = true
        case let .once(day, hour, minute):
            components.year = day.year
            components.month = day.month
            components.day = day.day
            components.hour = hour
            components.minute = minute
            repeats = false
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: repeats)
        try await center.add(UNNotificationRequest(
            identifier: notice.id, content: content, trigger: trigger
        ))
    }

    func removePending(ids: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: ids.filter(Self.isOrbit))
    }

    func removeDelivered(ids: [String]) async {
        center.removeDeliveredNotifications(withIdentifiers: ids.filter(Self.isOrbit))
    }

    private static func isOrbit(_ id: String) -> Bool { id.hasPrefix(StoredNotice.idPrefix) }

    private static func stored(id: String, userInfo: [AnyHashable: Any]) -> StoredNotice? {
        guard isOrbit(id) else { return nil }
        return StoredNotice(id: id, userInfo: userInfo)
    }
}
#endif
