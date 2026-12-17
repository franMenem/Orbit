import Foundation
import Testing
@testable import Orbit

/// Which `orbit.` notices the system centre holds that Orbit can no longer
/// read, so the centre can clear them. Never touches ids outside `orbit.`.
struct NotificationUnparseableIDTests {

    private typealias Entry = (id: String, userInfo: [AnyHashable: Any])

    private let valid: [AnyHashable: Any] = [
        "orbit.kind": "summary", "orbit.fingerprint": "Orbit|x|daily-08:00",
    ]

    private func unparseable(_ entries: [Entry]) -> [String] {
        StoredNotice.unparseableOrbitIDs(in: entries)
    }

    @Test func orbitIDWithUnknownKindIsUnparseable() {
        let entries: [Entry] = [("orbit.spike.bulk.3", ["orbit.kind": "bulk", "orbit.fingerprint": "f"])]
        #expect(unparseable(entries) == ["orbit.spike.bulk.3"])
    }

    @Test func orbitIDWithoutFingerprintIsUnparseable() {
        let entries: [Entry] = [("orbit.summary", ["orbit.kind": "summary"])]
        #expect(unparseable(entries) == ["orbit.summary"])
    }

    @Test func orbitIDWithEmptyUserInfoIsUnparseable() {
        let entries: [Entry] = [("orbit.due.old", [:])]
        #expect(unparseable(entries) == ["orbit.due.old"])
    }

    @Test func parseableOrbitIDIsLeftAlone() {
        let entries: [Entry] = [("orbit.summary", valid)]
        #expect(unparseable(entries).isEmpty)
    }

    @Test func idsOutsideTheOrbitPrefixAreNeverReturned() {
        let entries: [Entry] = [
            ("com.other.reminder", [:]),
            ("orbit", [:]),          // no dot: not ours
            ("Orbit.summary", [:]),  // the prefix is case-sensitive
            ("x.orbit.summary", [:]),
        ]
        #expect(unparseable(entries).isEmpty)
    }

    @Test func onlyTheBrokenOnesAreReturnedInOrder() {
        let entries: [Entry] = [
            ("orbit.b", [:]), ("orbit.summary", valid), ("other", [:]), ("orbit.a", [:]),
        ]
        #expect(unparseable(entries) == ["orbit.b", "orbit.a"])
    }
}
