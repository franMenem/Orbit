import Foundation
@testable import Orbit

/// In-memory stand-in for the system notification centre. Tests never touch
/// the real one.
actor FakeNotificationCenter: NotificationCenterClient {
    // Configurable behaviour
    var auth: NotificationAuthorization = .authorized
    var dropAddsFor: Set<String> = []
    var addDelay: Duration?
    var hangAuthorizationRequest = false

    // State
    private var pendingByID: [String: StoredNotice] = [:]
    private var deliveredByID: [String: StoredNotice] = [:]

    // Counters (every attempt is recorded, including dropped adds)
    private(set) var addedIDs: [String] = []
    /// Adds whose id was already delivered: on the real centre these drop the delivered one.
    private(set) var addedWhileDeliveredIDs: [String] = []
    private(set) var removedPendingIDs: [String] = []
    private(set) var removedDeliveredIDs: [String] = []
    private(set) var authorizationRequests = 0

    // MARK: Configuration

    func setAuth(_ value: NotificationAuthorization) { auth = value }
    func setDropAdds(for ids: Set<String>) { dropAddsFor = ids }
    func setAddDelay(_ value: Duration?) { addDelay = value }
    func setHangAuthorizationRequest(_ value: Bool) { hangAuthorizationRequest = value }

    func seedPending(_ notices: [StoredNotice]) {
        for notice in notices { pendingByID[notice.id] = notice }
    }

    func seedDelivered(_ notices: [StoredNotice]) {
        for notice in notices { deliveredByID[notice.id] = notice }
    }

    func pendingSorted() -> [StoredNotice] {
        pendingByID.values.sorted { $0.id < $1.id }
    }

    // MARK: NotificationCenterClient

    func authorization() async -> NotificationAuthorization { auth }

    func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        if hangAuthorizationRequest {
            // Suspends for (practically) ever without spinning; a cancelled task gives up.
            try? await Task.sleep(for: .seconds(1_000_000))
            return false
        }
        if auth == .notDetermined { auth = .authorized }
        return auth == .authorized
    }

    func pending() async -> [StoredNotice] { pendingSorted() }

    func delivered() async -> [StoredNotice] {
        deliveredByID.values.sorted { $0.id < $1.id }
    }

    func add(_ notice: PlannedNotice) async throws {
        addedIDs.append(notice.id)
        if deliveredByID[notice.id] != nil { addedWhileDeliveredIDs.append(notice.id) }
        if let addDelay { try? await Task.sleep(for: addDelay) }
        // A dropped add is accepted by the centre but never shows up as pending.
        guard !dropAddsFor.contains(notice.id) else { return }
        pendingByID[notice.id] = notice.stored   // same id replaces
    }

    func removePending(ids: [String]) async {
        removedPendingIDs.append(contentsOf: ids)
        for id in ids { pendingByID[id] = nil }
    }

    func removeDelivered(ids: [String]) async {
        removedDeliveredIDs.append(contentsOf: ids)
        for id in ids { deliveredByID[id] = nil }
    }
}
