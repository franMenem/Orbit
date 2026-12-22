import Foundation
import Testing
@testable import Orbit

/// Decoding of the JSON preview printed by the history sync script.
/// Every test uses literal JSON: no script is launched and no file is read.
struct HistorySyncPreviewTests {

    // MARK: - Helpers

    /// 2026-12-19T15:26:01Z
    private let sampleDate = Date(timeIntervalSince1970: 1_797_693_961)

    private func row(code: String, title: String, note: String = "null") -> String {
        """
        {"project": "Rover", "code": "\(code)", "title": "\(title)", "status": "done",
         "priority": 2, "client_note": \(note), "client_note_at": "2026-12-19T15:26:01Z",
         "created_at": "2026-12-19T15:26:01Z", "updated_at": null}
        """
    }

    private var acme: String {
        """
        {"workspace": "Acme Robotics", "blocked": false, "reasons": [], "warnings": ["Old snapshot"],
         "last_synced_at": null, "snapshot_latest": "2026-12-19T15:26:01Z", "hash": "aaaa",
         "counts": {"insert": 1, "update": 1, "delete": 1, "unchanged": 4},
         "inserts": [\(row(code: "ROV-1", title: "Add arm", note: "\"Arm added\""))],
         "updates": [\(row(code: "ROV-2", title: "Fix wheel", note: "\"Wheel fixed\""))],
         "deletes": [\(row(code: "ROV-3", title: "Old task"))],
         "no_note": [\(row(code: "ROV-4", title: "Internal one")), \(row(code: "ROV-5", title: "Internal two"))],
         "sensitive": [{"project": "Rover", "code": "ROV-1", "fields": ["client_note"],
                        "kinds": ["email"], "allowed": false}]}
        """
    }

    private var globex: String {
        """
        {"workspace": "Globex", "blocked": true, "reasons": ["Unreviewed sensitive text"], "warnings": [],
         "last_synced_at": "2026-12-19T15:26:01Z", "snapshot_latest": null, "hash": "bbbb",
         "counts": {"insert": 7, "update": 5, "delete": 3, "unchanged": 2},
         "inserts": [], "updates": [], "deletes": [], "no_note": [], "sensitive": []}
        """
    }

    private func workspace(_ name: String, blocked: Bool, insert: Int = 0) -> String {
        """
        {"workspace": "\(name)", "blocked": \(blocked), "reasons": [], "warnings": [],
         "last_synced_at": null, "snapshot_latest": null, "hash": "cccc",
         "counts": {"insert": \(insert), "update": 0, "delete": 0, "unchanged": 0},
         "inserts": [], "updates": [], "deletes": [], "no_note": [], "sensitive": []}
        """
    }

    private func preview(pendingInbox: Int = 0,
                         snapshotLatest: String = "\"2026-12-19T15:26:01Z\"",
                         workspaces: [String]? = nil) -> String {
        """
        {"host": "example-host.neon.tech", "hash": "0123456789abcdef",
         "pending_inbox": \(pendingInbox), "snapshot_latest": \(snapshotLatest),
         "warnings": ["Global warning"],
         "purges": [{"workspace": "Initech", "rows": 3, "in_neon": true}],
         "workspaces": [\((workspaces ?? [acme, globex]).joined(separator: ","))]}
        """
    }

    private func decode(_ json: String) throws -> HistorySyncPreview {
        try HistorySyncPreview.decode(Data(json.utf8))
    }

    // MARK: - Decoding

    @Test func decodesEveryField() throws {
        let result = try decode(preview())

        #expect(result.host == "example-host.neon.tech")
        #expect(result.hash == "0123456789abcdef")
        #expect(result.pendingInbox == 0)
        #expect(result.snapshotLatest == sampleDate)
        #expect(result.warnings == ["Global warning"])
        #expect(result.purges == [.init(workspace: "Initech", rows: 3, inNeon: true)])

        try #require(result.workspaces.count == 2)
        let first = result.workspaces[0]
        #expect(first.id == "Acme Robotics")
        #expect(!first.blocked)
        #expect(first.warnings == ["Old snapshot"])
        #expect(first.lastSyncedAt == nil)
        #expect(first.snapshotLatest == sampleDate)
        #expect(first.hash == "aaaa")
        #expect(first.counts == .init(insert: 1, update: 1, delete: 1, unchanged: 4))
        #expect(first.inserts == [.init(project: "Rover", code: "ROV-1", title: "Add arm", status: "done",
                                        priority: 2, clientNote: "Arm added", clientNoteAt: sampleDate,
                                        createdAt: sampleDate, updatedAt: nil)])
        #expect(first.updates.map(\.code) == ["ROV-2"])
        #expect(first.deletes.map(\.code) == ["ROV-3"])
        #expect(first.deletes.first?.clientNote == nil)
        #expect(first.noNote.count == 2)
        try #require(first.sensitive.count == 1)
        #expect(first.sensitive[0] == .init(project: "Rover", code: "ROV-1", fields: ["client_note"],
                                            kinds: ["email"], allowed: false))
        #expect(!first.sensitive[0].allowed)

        #expect(result.workspaces[1].blocked)
        #expect(result.workspaces[1].reasons == ["Unreviewed sensitive text"])
        #expect(result.workspaces[1].lastSyncedAt == sampleDate)
    }

    @Test func decodesTheScriptDateFormat() throws {
        #expect(try decode(preview()).snapshotLatest == sampleDate)
        #expect(try decode(preview(snapshotLatest: "null")).snapshotLatest == nil)
    }

    @Test(arguments: ["2026-12-19T15:26:01+00:00", "2026-12-19T15:26:01.123456Z"])
    func toleratesOffsetAndFractionalSeconds(text: String) throws {
        let date = try #require(try decode(preview(snapshotLatest: "\"\(text)\"")).snapshotLatest)
        #expect(abs(date.timeIntervalSince(sampleDate)) < 1)
    }

    @Test func malformedDateThrows() {
        #expect(throws: DecodingError.self) {
            try decode(preview(snapshotLatest: "\"yesterday\""))
        }
    }

    @Test func ignoresUnknownKeys() throws {
        let extended = workspace("Acme Robotics", blocked: false)
            .replacingOccurrences(of: "\"hash\":", with: "\"extra_field\": 1, \"hash\":")
        let json = preview(workspaces: [extended])
            .replacingOccurrences(of: "\"host\":", with: "\"extra_root\": [true], \"host\":")
        #expect(json.contains("extra_field") && json.contains("extra_root"))

        #expect(try decode(json).workspaces.map(\.workspace) == ["Acme Robotics"])
    }

    @Test func missingRequiredKeyThrows() {
        let json = preview().replacingOccurrences(of: "\"hash\": \"0123456789abcdef\",", with: "")
        #expect(!json.contains("0123456789abcdef"))
        #expect(throws: DecodingError.self) { try decode(json) }
    }

    // MARK: - Derived values

    @Test func canUploadIsFalseWithPendingInbox() throws {
        #expect(!(try decode(preview(pendingInbox: 2)).canUpload))
    }

    @Test func canUploadIsFalseWhenEveryWorkspaceIsBlocked() throws {
        let json = preview(workspaces: [workspace("Globex", blocked: true, insert: 1)])
        #expect(!(try decode(json).canUpload))
    }

    @Test func canUploadIsTrueWithNoChanges() throws {
        let json = preview(workspaces: [workspace("Acme Robotics", blocked: false)])
        #expect(try decode(json).canUpload)
    }

    @Test func totalsSkipBlockedWorkspaces() throws {
        let json = preview(workspaces: [acme, globex, workspace("Initech", blocked: false, insert: 2)])
        #expect(try decode(json).totals == .init(insert: 3, update: 1, delete: 1, unchanged: 4))
    }
}
