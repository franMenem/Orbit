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
