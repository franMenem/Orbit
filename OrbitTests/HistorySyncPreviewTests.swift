import Foundation
import Testing
@testable import Orbit

/// Decoding of the JSON preview printed by the history sync script.
/// Every test uses literal JSON: no script is launched and no file is read.
struct HistorySyncPreviewTests {

    // MARK: - Helpers

    private typealias Fixtures = HistorySyncPreviewFixtures

    /// 2026-12-19T15:26:01Z
    private let sampleDate = Date(timeIntervalSince1970: 1_797_693_961)

    private func decode(_ json: String) throws -> HistorySyncPreview {
        try HistorySyncPreview.decode(Data(json.utf8))
    }

    // MARK: - Decoding

    @Test func decodesEveryField() throws {
        let result = try decode(Fixtures.preview())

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
        #expect(try decode(Fixtures.preview()).snapshotLatest == sampleDate)
        #expect(try decode(Fixtures.preview(snapshotLatest: "null")).snapshotLatest == nil)
    }

    @Test(arguments: ["2026-12-19T15:26:01+00:00", "2026-12-19T15:26:01.123456Z"])
    func toleratesOffsetAndFractionalSeconds(text: String) throws {
        let date = try #require(try decode(Fixtures.preview(snapshotLatest: "\"\(text)\"")).snapshotLatest)
        #expect(abs(date.timeIntervalSince(sampleDate)) < 1)
    }

    @Test func malformedDateThrows() {
        #expect(throws: DecodingError.self) {
            try decode(Fixtures.preview(snapshotLatest: "\"yesterday\""))
        }
    }

    @Test func ignoresUnknownKeys() throws {
        let extended = Fixtures.workspace("Acme Robotics", blocked: false)
            .replacingOccurrences(of: "\"hash\":", with: "\"extra_field\": 1, \"hash\":")
        let json = Fixtures.preview(workspaces: [extended])
            .replacingOccurrences(of: "\"host\":", with: "\"extra_root\": [true], \"host\":")
        #expect(json.contains("extra_field") && json.contains("extra_root"))

        #expect(try decode(json).workspaces.map(\.workspace) == ["Acme Robotics"])
    }

    @Test func missingRequiredKeyThrows() {
        let json = Fixtures.preview().replacingOccurrences(of: "\"hash\": \"0123456789abcdef\",", with: "")
        #expect(!json.contains("0123456789abcdef"))
        #expect(throws: DecodingError.self) { try decode(json) }
    }

    // MARK: - Derived values

    @Test func canUploadIsFalseWithPendingInbox() throws {
        #expect(!(try decode(Fixtures.preview(pendingInbox: 2)).canUpload))
    }

    @Test func canUploadIsFalseWhenEveryWorkspaceIsBlocked() throws {
        let json = Fixtures.preview(workspaces: [Fixtures.workspace("Globex", blocked: true, insert: 1)])
        #expect(!(try decode(json).canUpload))
    }

    @Test func canUploadIsTrueWithNoChanges() throws {
        let json = Fixtures.preview(workspaces: [Fixtures.workspace("Acme Robotics", blocked: false)])
        #expect(try decode(json).canUpload)
    }

    @Test func totalsSkipBlockedWorkspaces() throws {
        let third = Fixtures.workspace("Initech", blocked: false, insert: 2)
        let json = Fixtures.preview(workspaces: [Fixtures.acme, Fixtures.globex, third])
        #expect(try decode(json).totals == .init(insert: 3, update: 1, delete: 1, unchanged: 4))
    }
}
