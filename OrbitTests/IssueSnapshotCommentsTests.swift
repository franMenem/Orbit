import Foundation
import SwiftData
import Testing
@testable import Orbit

/// Comments in `Export/issues.json`. Every test uses an in-memory container and
/// its own temporary folders: nothing touches the real Inbox, Export or store.
@MainActor
struct IssueSnapshotCommentsTests {

    // MARK: - Helpers

    private struct Env {
        let container: ModelContainer
        let context: ModelContext
        let root: URL
        let exportURL: URL
        let issue: Orbit.Issue
    }

    private func makeEnv() throws -> Env {
        let config = ModelConfiguration(
            schema: ContainerFactory.schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        let context = container.mainContext

        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Orbit")
        project.workspace = workspace
        context.insert(project)
        let issue = Orbit.Issue(title: "Task")
        issue.project = project
        issue.code = Orbit.Issue.makeCode(for: project)
        project.issues?.append(issue)
        context.insert(issue)
        try context.save()

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitCommentsTests-\(UUID().uuidString)", isDirectory: true)
        return Env(container: container, context: context, root: root,
                   exportURL: root.appendingPathComponent("Export/issues.json"), issue: issue)
    }

    @discardableResult
    private func addComment(_ env: Env, _ text: String, at date: Date, id: UUID? = nil) -> Orbit.Comment {
        let comment = Orbit.Comment(text: text)
        comment.createdAt = date
        if let id { comment.id = id }
        comment.issue = env.issue
        env.issue.comments?.append(comment)
        env.context.insert(comment)
        return comment
    }

    /// The exported row for `code`, read back from the file with JSONSerialization.
    private func exportedRow(_ url: URL, code: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try #require(rows.first { $0["code"] as? String == code })
    }

    private func exportedComments(_ url: URL, code: String) -> [[String: Any]] {
        ((try? exportedRow(url, code: code))?["comments"] as? [[String: Any]]) ?? []
    }

    private func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    // MARK: - Tests

    @Test func issueWithoutCommentsExportsEmptyArray() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let exporter = IssueSnapshotExporter(exportURL: env.exportURL)
        #expect(exporter.export(from: env.context))

        let row = try exportedRow(env.exportURL, code: env.issue.code)
        let comments = try #require(row["comments"], "the comments key must exist")
        #expect(!(comments is NSNull))
        #expect((comments as? [Any])?.isEmpty == true)
    }

    @Test func commentsAreOrderedOldestFirstWithStableTiebreak() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // Inserted out of order.
        addComment(env, "third", at: base.addingTimeInterval(300))
        addComment(env, "first", at: base)
        let idLow = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let idHigh = UUID(uuidString: "FFFFFFFF-0000-0000-0000-000000000002")!
        // Same createdAt: the tiebreak is the id, regardless of insertion order.
        addComment(env, "tie-high", at: base.addingTimeInterval(100), id: idHigh)
        addComment(env, "tie-low", at: base.addingTimeInterval(100), id: idLow)
        try env.context.save()

        let exporter = IssueSnapshotExporter(exportURL: env.exportURL)
        #expect(exporter.export(from: env.context))
        let comments = exportedComments(env.exportURL, code: env.issue.code)

        #expect(comments.map { $0["text"] as? String } == ["first", "tie-low", "tie-high", "third"])
        #expect(comments[1]["id"] as? String == idLow.uuidString)
        #expect(comments[2]["id"] as? String == idHigh.uuidString)
        #expect(comments[0]["created_at"] as? String == "2023-11-14T22:13:20Z")
        #expect(comments[1]["created_at"] as? String == "2023-11-14T22:15:00Z")
        for comment in comments {
            #expect(Set(comment.keys) == ["created_at", "id", "text"])
            let created = try #require(comment["created_at"] as? String)
            #expect(created.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/) != nil)
        }
    }

    @Test func commentTextIsExportedVerbatim() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let text = "  [client] line one\nline \"two\"\r\nbackslash \\ tab\t café 🚀  \n"
        addComment(env, text, at: Date(timeIntervalSince1970: 1_700_000_000))
        try env.context.save()

        let exporter = IssueSnapshotExporter(exportURL: env.exportURL)
        #expect(exporter.export(from: env.context))
        let comments = exportedComments(env.exportURL, code: env.issue.code)
        #expect(comments.count == 1)
        #expect(comments.first?["text"] as? String == text)
    }

    @Test func exportIsByteStableWhenNothingChanges() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        addComment(env, "a", at: base)
        addComment(env, "b", at: base)
        try env.context.save()

        #expect(try IssueSnapshotExporter.snapshotData(from: env.context)
                == IssueSnapshotExporter.snapshotData(from: env.context))
        let exporter = IssueSnapshotExporter(exportURL: env.exportURL)
        #expect(exporter.export(from: env.context))
        #expect(!exporter.export(from: env.context))
    }

    @Test func editingOrDeletingACommentUpdatesTheExport() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let inbox = env.root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let original = addComment(env, "original", at: base)
        try env.context.save()

        let sync = InboxSync(importer: InboxImporter(inboxURL: inbox),
                             exporter: IssueSnapshotExporter(exportURL: env.exportURL),
                             exportDebounce: .milliseconds(150), watchDebounce: 0.1)
        sync.start(context: env.context)
        defer { sync.stop() }

        func texts() -> [String] {
            exportedComments(env.exportURL, code: env.issue.code).compactMap { $0["text"] as? String }
        }
        // 1. export on launch has the existing comment
        #expect(texts() == ["original"])

        // 2. create + save
        let added = addComment(env, "added", at: base.addingTimeInterval(60))
        try env.context.save()
        #expect(await eventually { texts() == ["original", "added"] })

        // 3. edit + save
        added.text = "edited"
        try env.context.save()
        #expect(await eventually { texts() == ["original", "edited"] })

        // 4. delete the way the UI does
        env.issue.comments?.removeAll { $0 === added }
        env.context.delete(added)
        try env.context.save()
        #expect(await eventually { texts() == ["original"] })
        _ = original
    }
}
