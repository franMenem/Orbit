import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Orbit

/// All tests use an in-memory ModelContainer (no CloudKit) and their
/// own temporary directory: they never touch the real Inbox.
@MainActor
struct InboxImporterTests {

    // MARK: - Helpers

    private struct Env {
        let container: ModelContainer
        let context: ModelContext
        let inbox: URL
        let importer: InboxImporter
        let workspace: Workspace
    }

    private func makeEnv(createInboxDir: Bool = true, withWorkspace: Bool = true) throws -> Env {
        let config = ModelConfiguration(
            schema: ContainerFactory.schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        let context = container.mainContext

        let workspace = Workspace(name: "WS")
        if withWorkspace { context.insert(workspace) }
        try context.save()

        let inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitInboxTests-\(UUID().uuidString)", isDirectory: true)
        if createInboxDir {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        }
        return Env(container: container, context: context, inbox: inbox,
                   importer: InboxImporter(inboxURL: inbox), workspace: workspace)
    }

    @discardableResult
    private func write(_ json: String, named name: String = "\(UUID().uuidString).json", in inbox: URL) throws -> URL {
        let url = inbox.appendingPathComponent(name)
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func files(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func issues(_ ctx: ModelContext) throws -> [Orbit.Issue] {
        try ctx.fetch(FetchDescriptor<Orbit.Issue>())
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
    }

    // MARK: - Tests

    @Test func decodesAndMapsFullFile() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = Project(name: "Orbit")
        project.workspace = env.workspace
        env.context.insert(project)
        try env.context.save()

        let id = "c0360e2a-a62c-49fe-a4bf-a2d47dea8232"
        let file = try write("""
        {"title": "Review the café configuration", "project": "Orbit", "details": "Détail naïve façade", "status": "inProgress", "priority": 3, "due_date": "2026-11-10", "id": "\(id)"}
        """, named: "\(id).json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 1)
        #expect(summary.failed == 0)
        let all = try issues(env.context)
        #expect(all.count == 1)
        let issue = try #require(all.first)
        #expect(issue.title == "Review the café configuration")
        #expect(issue.details == "Détail naïve façade")
        #expect(issue.status == .inProgress)
        #expect(issue.priority == .high)
        #expect(issue.dueDate == day(2026, 11, 10))
        #expect(issue.id == UUID(uuidString: id))
        #expect(issue.code == "ORB-1")
        #expect(issue.project?.persistentModelID == project.persistentModelID)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func nullDueDateAndEmptyDetails() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try seedProject(env, name: "General")
        try write("""
        {"title": "No date", "project": "General", "details": "", "status": "backlog", "priority": 0, "due_date": null, "id": "\(UUID().uuidString)"}
        """, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 1)
        let issue = try #require(try issues(env.context).first)
        #expect(issue.dueDate == nil)
        #expect(issue.details == "")
        #expect(issue.status == .backlog)
        #expect(issue.priority == IssuePriority.none)
    }

    @Test func unknownProjectFailsAndIsNotCreated() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try write(#"{"title": "A", "project": "New Project", "status": "todo", "priority": 1}"#, named: "a.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 0 && summary.failed == 1)
        #expect(files(in: env.inbox.appendingPathComponent("Failed")) == ["a.json"])
        #expect(try env.context.fetchCount(FetchDescriptor<Project>()) == 0)
        #expect(try issues(env.context).isEmpty)
        let msg = InboxImporter.ImportError.unknownProject("New Project", workspace: nil).errorDescription
        #expect(msg?.contains("create_project") == true)
    }

    @Test func projectsAreMatchedPerWorkspaceWithOptionalWorkspaceKey() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let other = Workspace(name: "Other")
        other.createdAt = env.workspace.createdAt.addingTimeInterval(1)
        env.context.insert(other)
        let inWS = try seedProject(env, name: "Orbit")
        let inOther = Project(name: "orbit")
        inOther.workspace = other
        env.context.insert(inOther)
        try env.context.save()

        // Without workspace: ambiguous -> Failed/, and the message asks for "workspace".
        try write(#"{"title": "A", "project": "ORBIT"}"#, named: "a.json", in: env.inbox)
        // With workspace (trimmed, case-insensitive): lands in the right project.
        try write(#"{"title": "B", "project": "Orbit", "workspace": " other "}"#, named: "b.json", in: env.inbox)
        try write(#"{"title": "C", "project": "Orbit", "workspace": "WS"}"#, named: "c.json", in: env.inbox)
        // Unknown workspace / project not in that workspace.
        try write(#"{"title": "D", "project": "Orbit", "workspace": "Nope"}"#, named: "d.json", in: env.inbox)
        try write(#"{"title": "E", "project": "Nada", "workspace": "WS"}"#, named: "e.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 2 && summary.failed == 3)
        #expect(files(in: env.inbox.appendingPathComponent("Failed")) == ["a.json", "d.json", "e.json"])
        #expect(inOther.unwrappedIssues.map(\.title) == ["B"])
        #expect(inWS.unwrappedIssues.map(\.title) == ["C"])
        #expect(try env.context.fetchCount(FetchDescriptor<Project>()) == 2)
        let msg = InboxImporter.ImportError.ambiguousProject("ORBIT", workspaces: ["Other", "WS"]).errorDescription
        #expect(msg?.contains("pass \"workspace\"") == true && msg?.contains("\"Other\", \"WS\"") == true)
    }

    @Test func updateIssueProjectWithWorkspaceKey() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let other = Workspace(name: "Other")
        env.context.insert(other)
        let a = try seedProject(env, name: "Orbit")
        let dupOther = Project(name: "Orbit")
        dupOther.workspace = other
        env.context.insert(dupOther)
        let target = try seedProject(env, name: "Target")
        let i = try addIssue(env, a)
        try env.context.save()

        // Ambiguous without workspace -> fails, issue untouched.
        try write(#"{"action": "update", "code": "\#(i.code)", "project": "Orbit"}"#, named: "1.json", in: env.inbox)
        // "workspace" without "project" is rejected, not silently ignored.
        try write(#"{"action": "update", "code": "\#(i.code)", "workspace": "Other"}"#, named: "2.json", in: env.inbox)
        // Unknown project: fails, no auto-create.
        try write(#"{"action": "update", "code": "\#(i.code)", "project": "Ghost"}"#, named: "3.json", in: env.inbox)
        var summary = env.importer.importPending(into: env.context)
        #expect(summary.failed == 3 && summary.updated == 0)
        #expect(i.project?.persistentModelID == a.persistentModelID)
        #expect(try env.context.fetchCount(FetchDescriptor<Project>()) == 3)

        try write(#"{"action": "update", "code": "\#(i.code)", "project": "Orbit", "workspace": "Other"}"#, named: "4.json", in: env.inbox)
        summary = env.importer.importPending(into: env.context)
        #expect(summary.updated == 1)
        #expect(i.project?.persistentModelID == dupOther.persistentModelID)
        _ = target
    }

    @Test func existingProjectMatchesCaseInsensitiveAndTrimmed() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = Project(name: "Orbit")
        project.workspace = env.workspace
        env.context.insert(project)
        try env.context.save()
        try write(#"{"title": "A", "project": "  ORBIT  "}"#, in: env.inbox)

        env.importer.importPending(into: env.context)

        #expect(try env.context.fetchCount(FetchDescriptor<Project>()) == 1)
        #expect(project.unwrappedIssues.count == 1)
    }

    @Test func invalidFilesGoToFailedAndOthersStillImport() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try seedProject(env, name: "P")
        try write("this is not json", named: "bad1.json", in: env.inbox)
        try write(#"{"title": "X", "project": "P", "status": "nope", "priority": 1}"#, named: "bad2.json", in: env.inbox)
        try write(#"{"title": "X", "project": "P", "due_date": "2026-13-45"}"#, named: "bad3.json", in: env.inbox)
        try write(#"{"title": "   ", "project": "P"}"#, named: "bad4.json", in: env.inbox)
        try write(#"{"title": "Good", "project": "P"}"#, named: "good.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.failed == 4)
        #expect(summary.imported == 1)
        #expect(try issues(env.context).map(\.title) == ["Good"])
        #expect(files(in: env.inbox) == ["Failed"])
        #expect(files(in: env.importer.failedURL) == ["bad1.json", "bad2.json", "bad3.json", "bad4.json"])
    }

    @Test func missingFolderIsNoOp() throws {
        let env = try makeEnv(createInboxDir: false)
        let summary = env.importer.importPending(into: env.context)
        #expect(summary == InboxImporter.Summary())
        #expect(!FileManager.default.fileExists(atPath: env.inbox.path))
        #expect(try issues(env.context).isEmpty)
    }

    @Test func noWorkspaceKeepsFileInInbox() throws {
        let env = try makeEnv(withWorkspace: false)
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let file = try write(#"{"title": "A", "project": "P"}"#, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.deferred == 1)
        #expect(summary.failed == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try issues(env.context).isEmpty)
    }

    @Test func alreadyImportedIdIsNotDuplicated() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try seedProject(env, name: "P")
        let json = #"{"title": "A", "project": "P", "id": "\#(UUID().uuidString)"}"#
        let f1 = try write(json, named: "a.json", in: env.inbox)
        env.importer.importPending(into: env.context)
        // Simulates a crash between save and delete: the file reappears.
        try json.write(to: f1, atomically: true, encoding: .utf8)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.duplicates == 1)
        #expect(try issues(env.context).count == 1)
        #expect(files(in: env.inbox).isEmpty)
    }

    @Test func ignoresNonJsonFilesAndFailedFolder() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try write("hello", named: "notes.txt", in: env.inbox)
        try FileManager.default.createDirectory(at: env.importer.failedURL, withIntermediateDirectories: true)
        try write("broken", named: "old.json", in: env.importer.failedURL)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary == InboxImporter.Summary())
        #expect(files(in: env.inbox) == ["Failed", "notes.txt"])
        #expect(files(in: env.importer.failedURL) == ["old.json"])
    }

    // MARK: - Helpers (acciones, labels, snapshot)

    /// Writes a file with an explicit creation date, so the
    /// "oldest first" order is deterministic in tests.
    @discardableResult
    private func writeAt(_ seconds: TimeInterval, _ json: String, in inbox: URL) throws -> URL {
        let url = try write(json, in: inbox)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_000_000 + seconds)], ofItemAtPath: url.path)
        return url
    }

    @discardableResult
    private func seedProject(_ env: Env, name: String = "Orbit", in workspace: Workspace? = nil) throws -> Project {
        let project = Project(name: name)
        project.workspace = workspace ?? env.workspace
        env.context.insert(project)
        try env.context.save()
        return project
    }

    private func issue(code: String, _ ctx: ModelContext) throws -> Orbit.Issue? {
        try ctx.fetch(FetchDescriptor<Orbit.Issue>()).first { $0.code == code }
    }

    private func labelNames(_ i: Orbit.Issue) -> [String] { i.unwrappedLabels.map(\.name) }

    private func addIssue(_ env: Env, _ project: Project, title: String = "T") throws -> Orbit.Issue {
        let i = Orbit.Issue(title: title)
        i.project = project
        i.code = Orbit.Issue.makeCode(for: project)
        project.issues?.append(i)
        env.context.insert(i)
        try env.context.save()
        return i
    }

    // MARK: - create: solution + labels

    @Test func createWithLabelsAndSolution() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        _ = try seedProject(env)
        let existing = Orbit.Label(name: "Bug", colorHex: "#123456")
        existing.workspace = env.workspace
        env.workspace.labels?.append(existing)
        env.context.insert(existing)
        try env.context.save()

        try write("""
        {"action": "create", "title": "A", "project": "Orbit", "solution": "Restart", "labels": ["  bug ", "api", "API", "   ", ""]}
        """, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 1)
        let i = try #require(try issues(env.context).first)
        #expect(i.solution == "Restart")
        #expect(labelNames(i) == ["Bug", "api"])   // "bug" matched the existing one; "api"/"API" collapse
        let all = try env.context.fetch(FetchDescriptor<Orbit.Label>())
        #expect(all.count == 2)
        let api = try #require(all.first { $0.name == "api" })
        #expect(api.workspace?.persistentModelID == env.workspace.persistentModelID)
        #expect(api.colorHex == SwiftUI.Color.labelPalette[0].hex)
        #expect(existing.issues?.count == 1)   // both sides of the relationship
    }

    @Test func absentActionIsCreateAndInvalidActionFails() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try seedProject(env, name: "P")
        try write(#"{"title": "No action", "project": "P"}"#, named: "ok.json", in: env.inbox)
        try write(#"{"action": "explode", "title": "X", "project": "P"}"#, named: "bad.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 1)
        #expect(summary.failed == 1)
        #expect(try issues(env.context).map(\.title) == ["No action"])
        #expect(files(in: env.importer.failedURL) == ["bad.json"])
    }

    // MARK: - update

    @Test func updateChangesOnlyPresentKeys() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let i = try addIssue(env, project, title: "Original")
        i.details = "d"; i.priority = .low; i.dueDate = day(2026, 11, 10)
        i.updatedAt = Date(timeIntervalSince1970: 0)
        try env.context.save()

        let file = try write(#"{"action": "update", "id": "\#(UUID().uuidString)", "code": "ORB-1", "status": "done", "solution": "Ready"}"#, in: env.inbox)
        let summary = env.importer.importPending(into: env.context)

        #expect(summary.updated == 1)
        #expect(i.status == .done)
        #expect(i.solution == "Ready")
        #expect(i.title == "Original")
        #expect(i.details == "d")
        #expect(i.priority == .low)
        #expect(i.dueDate == day(2026, 11, 10))
        #expect(i.updatedAt > Date(timeIntervalSince1970: 1))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func updateAllScalarFieldsAndDueDateNullClears() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let i = try addIssue(env, project)
        i.dueDate = day(2026, 11, 10)
        try env.context.save()

        try writeAt(0, #"{"action": "update", "code": "orb-1", "title": " New ", "details": "dd", "priority": 4, "due_date": "2026-12-01"}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        #expect(i.title == "New")
        #expect(i.details == "dd")
        #expect(i.priority == .urgent)
        #expect(i.dueDate == day(2026, 12, 1))

        try writeAt(1, #"{"action": "update", "code": "ORB-1", "due_date": null}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        #expect(i.dueDate == nil)
    }

    @Test func updateLabelsReplacesWholeSet() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let i = try addIssue(env, project)
        try write(#"{"action": "update", "code": "ORB-1", "labels": ["a", "b"]}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        #expect(labelNames(i) == ["a", "b"])

        try write(#"{"action": "update", "code": "ORB-1", "labels": ["B", "c"]}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        #expect(labelNames(i) == ["b", "c"])
        let a = try #require(try env.context.fetch(FetchDescriptor<Orbit.Label>()).first { $0.name == "a" })
        #expect((a.issues ?? []).isEmpty)

        try write(#"{"action": "update", "code": "ORB-1", "labels": []}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        #expect(labelNames(i).isEmpty)
    }

    /// A label the issue already had must survive an update that lists it again.
    /// The loss this guards against hit each such label about half the time, so
    /// with 20 labels a regression cannot slip through by chance.
    @Test func updateKeepsTheLabelsTheIssueAlreadyHad() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try expectRelinkedLabelsToStay(env)
    }

    /// The same with an UndoManager, which the app sets on its main context.
    @Test func updateKeepsLabelsWithAnUndoManager() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        env.context.undoManager = UndoManager()
        try expectRelinkedLabelsToStay(env)
    }

    private func expectRelinkedLabelsToStay(_ env: Env) throws {
        let project = try seedProject(env)
        let i = try addIssue(env, project)
        let names = (10..<30).map { "l\($0)" }
        let list = names.map { "\"\($0)\"" }.joined(separator: ",")
        let order = #"{"action": "update", "code": "ORB-1", "labels": [\#(list)]}"#

        // The first order creates the labels; each later one lists them again.
        for round in 0..<6 {
            try writeAt(TimeInterval(round), order, in: env.inbox)
            env.importer.importPending(into: env.context)
            #expect(labelNames(i) == names)
        }
        // What was stored, not only what the importer's context holds.
        let other = ModelContext(env.container)
        let stored = try #require(try other.fetch(FetchDescriptor<Orbit.Issue>()).first)
        #expect(labelNames(stored) == names)
    }

    @Test func updateMovesProjectKeepingCode() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let orbit = try seedProject(env)
        let i = try addIssue(env, orbit)
        try seedProject(env, name: "Other Project")

        try write(#"{"action": "update", "code": "ORB-1", "project": "Other Project"}"#, in: env.inbox)
        env.importer.importPending(into: env.context)

        #expect(i.project?.name == "Other Project")
        #expect(i.code == "ORB-1")
        #expect(orbit.unwrappedIssues.isEmpty)
        #expect(i.project?.unwrappedIssues.count == 1)
    }

    @Test func updateOrDeleteUnknownCodeGoesToFailed() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        _ = try addIssue(env, project)
        try write(#"{"action": "update", "code": "ORB-99", "status": "done"}"#, named: "u.json", in: env.inbox)
        try write(#"{"action": "delete", "code": "ZZZ-1"}"#, named: "d.json", in: env.inbox)
        try write(#"{"action": "update", "code": "ORB-1", "status": "nope"}"#, named: "bad-status.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.failed == 3)
        #expect(files(in: env.importer.failedURL) == ["bad-status.json", "d.json", "u.json"])
        #expect(try issues(env.context).count == 1)
    }

    // MARK: - delete

    @Test func deleteRemovesIssueWithCascadeAndKeepsLabels() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let i = try addIssue(env, project)
        let label = Orbit.Label(name: "x")
        label.workspace = env.workspace
        env.context.insert(label)
        i.labels = [label]; label.issues = [i]
        let comment = Orbit.Comment(text: "hello"); comment.issue = i; env.context.insert(comment)
        let att = Orbit.Attachment(filename: "f", contentType: "text/plain", data: Data([1])); att.issue = i; env.context.insert(att)
        try env.context.save()

        var notified = 0
        env.importer.willDeleteIssue = { _ in notified += 1 }
        try write(#"{"action": "delete", "id": "\#(UUID().uuidString)", "code": "ORB-1"}"#, in: env.inbox)
        let summary = env.importer.importPending(into: env.context)

        #expect(summary.deleted == 1)
        #expect(notified == 1)
        #expect(try issues(env.context).isEmpty)
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Comment>()) == 0)
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Attachment>()) == 0)
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Label>()) == 1)
        #expect((label.issues ?? []).isEmpty)
        #expect(project.unwrappedIssues.isEmpty)
    }

    /// Regression: a view holding a plain [Issue] must not touch a deleted model.
    @Test func issueHeldByAViewIsFilteredOutAfterImporterDelete() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let i = try addIssue(env, project)
        let held: [Orbit.Issue] = [i]            // what IssueListView keeps as `issues`
        #expect(held.live.count == 1)

        try write(#"{"action": "delete", "id": "\#(UUID().uuidString)", "code": "ORB-1"}"#, in: env.inbox)
        #expect(env.importer.importPending(into: env.context).deleted == 1)

        #expect(!i.isLive)
        #expect(held.live.isEmpty)                // stale array renders as empty, no crash
        #expect(project.unwrappedIssues.isEmpty)
    }

    @Test func createThenUpdateThenDeleteApplyInOrder() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try seedProject(env, name: "Orbit")
        // Names that would sort in reverse alphabetical order: creation date takes precedence.
        try writeAt(2, #"{"action": "update", "code": "ORB-1", "status": "done", "labels": ["l"]}"#, in: env.inbox)
        try writeAt(1, #"{"action": "create", "title": "Newer", "project": "Orbit"}"#, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        // Processing order: create (t=1) and then update (t=2).
        #expect(summary.imported == 1)
        #expect(summary.updated == 1)
        #expect(summary.failed == 0)
        let i = try #require(try issue(code: "ORB-1", env.context))
        #expect(i.status == .done)
        #expect(labelNames(i) == ["l"])

        try writeAt(3, #"{"action": "delete", "code": "ORB-1"}"#, in: env.inbox)
        #expect(env.importer.importPending(into: env.context).deleted == 1)
        #expect(try issues(env.context).isEmpty)
    }

    // MARK: - Snapshot

    @Test func snapshotContentAndFormat() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let exportURL = env.inbox.deletingLastPathComponent()
            .appendingPathComponent("OrbitExportTests-\(UUID().uuidString)/Export/issues.json")
        defer { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent().deletingLastPathComponent()) }
        let exporter = IssueSnapshotExporter(exportURL: exportURL)
        try seedProject(env, name: "Orbit")

        try writeAt(0, #"{"action": "create", "title": "First", "project": "Orbit", "details": "d", "solution": "s", "status": "inProgress", "priority": 3, "due_date": "2026-11-10", "labels": ["bug", "api"]}"#, in: env.inbox)
        try writeAt(1, #"{"action": "create", "title": "Segunda", "project": "Orbit"}"#, in: env.inbox)
        try writeAt(2, #"{"action": "create", "title": "Tercera", "project": "Orbit"}"#, in: env.inbox)
        try writeAt(3, #"{"action": "delete", "code": "ORB-3"}"#, in: env.inbox)
        env.importer.importPending(into: env.context)
        // Distinct, known creation dates to verify the order.
        for (n, i) in try issues(env.context).sorted(by: { $0.code < $1.code }).enumerated() {
            i.createdAt = Date(timeIntervalSince1970: 1_700_000_000 - Double(n) * 100)   // ORB-1 is the newest
            i.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        }
        try env.context.save()

        #expect(exporter.export(from: env.context))
        #expect(!exporter.export(from: env.context))   // unchanged: doesn't rewrite

        let data = try Data(contentsOf: exportURL)
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rows.map { $0["code"] as? String } == ["ORB-2", "ORB-1"])   // without the deleted one, by created_at
        let first = rows[1]
        #expect(first["title"] as? String == "First")
        #expect(first["project"] as? String == "Orbit")
        #expect(first["details"] as? String == "d")
        #expect(first["solution"] as? String == "s")
        #expect(first["status"] as? String == "inProgress")
        #expect(first["priority"] as? Int == 3)
        #expect(first["due_date"] as? String == "2026-11-10")
        #expect(first["labels"] as? [String] == ["api", "bug"])
        #expect(first["created_at"] as? String == "2023-11-14T22:13:20Z")
        #expect(first["updated_at"] as? String == "2023-11-14T22:13:20Z")
        #expect(first["workspace"] as? String == "WS")
        #expect(Set(first.keys) == ["code", "title", "project", "workspace", "details", "solution", "status", "priority", "due_date", "labels", "created_at", "updated_at", "comments"])
        #expect((first["comments"] as? [Any])?.isEmpty == true)
        // absent due_date → explicit null
        #expect(rows[0]["due_date"] is NSNull)
        // no leftover temp files
        #expect(files(in: exportURL.deletingLastPathComponent()) == ["issues.json"])
    }

    @Test func syncExportsAtStartAfterImportAndAfterUISave() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let exportURL = env.inbox.deletingLastPathComponent()
            .appendingPathComponent("OrbitExportTests-\(UUID().uuidString)/Export/issues.json")
        defer { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent().deletingLastPathComponent()) }
        let project = try seedProject(env)
        let i = try addIssue(env, project, title: "Before")

        let sync = InboxSync(importer: env.importer,
                             exporter: IssueSnapshotExporter(exportURL: exportURL),
                             exportDebounce: .milliseconds(150), watchDebounce: 0.1)
        sync.start(context: env.context)
        defer { sync.stop() }

        func titles() -> [String] {
            guard let d = try? Data(contentsOf: exportURL),
                  let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
            return rows.compactMap { $0["title"] as? String }
        }
        #expect(titles() == ["Before"])   // export on launch

        // Change "from the UI": edit + save → didSave → export with debounce.
        i.title = "Later"
        try env.context.save()
        #expect(await eventually { titles() == ["Later"] })
    }

    // MARK: - Watcher / live import

    private func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @Test func watcherPicksUpNewFileAndCreatesMissingFolder() async throws {
        let env = try makeEnv(createInboxDir: false)   // the folder doesn't exist: the watcher creates it
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let exportURL = env.inbox.deletingLastPathComponent()
            .appendingPathComponent("OrbitExportTests-\(UUID().uuidString)/Export/issues.json")
        defer { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent().deletingLastPathComponent()) }

        let sync = InboxSync(importer: env.importer,
                             exporter: IssueSnapshotExporter(exportURL: exportURL),
                             exportDebounce: .milliseconds(150), watchDebounce: 0.1)
        try seedProject(env, name: "Live")
        sync.start(context: env.context)
        defer { sync.stop() }
        #expect(FileManager.default.fileExists(atPath: env.inbox.path))

        let file = try write(#"{"title": "Live", "project": "Live"}"#, in: env.inbox)

        #expect(await eventually { (try? self.issues(env.context).count) == 1 })
        #expect(await eventually { !FileManager.default.fileExists(atPath: file.path) })
        #expect(await eventually { (try? String(contentsOf: exportURL, encoding: .utf8))?.contains("Live") == true })
    }

    // MARK: - add_comment

    @Test func addCommentDecodesAndAddsItTrimmed() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let target = try addIssue(env, project)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        target.updatedAt = stamp
        try env.context.save()

        let id = UUID()
        let file = try write("""
        {"action": "add_comment", "id": "\(id.uuidString.lowercased())", "code": " \(target.code.lowercased()) ", "text": "  [client] café\\nsecond line \\n "}
        """, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.imported == 1 && summary.failed == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let comment = try #require(target.unwrappedComments.first)
        #expect(target.unwrappedComments.count == 1)
        #expect(comment.id == id)
        #expect(comment.text == "[client] café\nsecond line")
        #expect(comment.issue?.persistentModelID == target.persistentModelID)
        // Same as the UI: commenting does not touch updatedAt.
        #expect(target.updatedAt == stamp)
        #expect(!env.context.hasChanges)
    }

    @Test func addCommentIsIdempotentById() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let target = try addIssue(env, try seedProject(env))
        let order = """
        {"action": "add_comment", "id": "\(UUID().uuidString)", "code": "\(target.code)", "text": "once"}
        """
        try write(order, in: env.inbox)
        #expect(env.importer.importPending(into: env.context).imported == 1)
        try write(order, in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.duplicates == 1 && summary.imported == 0 && summary.failed == 0)
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Comment>()) == 1)
        #expect(files(in: env.inbox).isEmpty)
    }

    @Test func invalidAddCommentGoesToFailed() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let project = try seedProject(env)
        let target = try addIssue(env, project)
        let twin = try addIssue(env, project)
        let other = try addIssue(env, project)
        twin.code = other.code
        try env.context.save()

        try write(#"{"action": "add_comment", "code": "\#(target.code)", "text": ""}"#, named: "empty.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(target.code)", "text": " \n\t "}"#, named: "blank.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "ZZZ-9", "text": "x"}"#, named: "unknown.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(other.code)", "text": "x"}"#, named: "ambiguous.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(target.code)"}"#, named: "notext.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.failed == 5 && summary.imported == 0)
        #expect(files(in: env.inbox.appendingPathComponent("Failed"))
                == ["ambiguous.json", "blank.json", "empty.json", "notext.json", "unknown.json"])
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Comment>()) == 0)
    }

    /// Two issues with the same code in two workspaces (same project name in both).
    private func seedTwins(_ env: Env) throws -> (mine: Orbit.Issue, other: Orbit.Issue) {
        let second = Workspace(name: "Second")
        env.context.insert(second)
        let mine = try addIssue(env, try seedProject(env, name: "Web"))
        let other = try addIssue(env, try seedProject(env, name: "Web", in: second))
        try env.context.save()
        #expect(mine.code == other.code)
        return (mine, other)
    }

    @Test func addCommentQualifiedByWorkspaceLandsOnlyOnThatIssue() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, other) = try seedTwins(env)

        try write(#"{"action": "add_comment", "code": "\#(other.code)", "workspace": " SECOND ", "text": "for second"}"#, in: env.inbox)
        #expect(env.importer.importPending(into: env.context).imported == 1)
        #expect(other.unwrappedComments.map(\.text) == ["for second"])
        #expect(mine.unwrappedComments.isEmpty)

        // Both filters, as the API sends them; a blank one is no filter.
        try write(#"{"action": "add_comment", "code": "\#(mine.code)", "workspace": "ws", "project": "web", "text": "for ws"}"#, in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(mine.code)", "workspace": "Second", "project": " ", "text": "again"}"#, in: env.inbox)
        #expect(env.importer.importPending(into: env.context).imported == 2)
        #expect(mine.unwrappedComments.map(\.text) == ["for ws"])
        #expect(Set(other.unwrappedComments.map(\.text)) == ["for second", "again"])
    }

    @Test func addCommentWithAmbiguousOrUnmatchedQualifierGoesToFailed() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, _) = try seedTwins(env)
        let code = mine.code

        try write(#"{"action": "add_comment", "code": "\#(code)", "text": "x"}"#, named: "unqualified.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(code)", "project": "Web", "text": "x"}"#, named: "sameproject.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(code)", "workspace": "Nope", "text": "x"}"#, named: "noworkspace.json", in: env.inbox)
        try write(#"{"action": "add_comment", "code": "\#(code)", "workspace": "WS", "project": "Nope", "text": "x"}"#, named: "noproject.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.failed == 4 && summary.imported == 0)
        #expect(try env.context.fetchCount(FetchDescriptor<Orbit.Comment>()) == 0)
    }

    // MARK: - update / delete on a repeated code

    @Test func updateNamingTheIssueChangesOnlyThatTwin() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, other) = try seedTwins(env)

        try write(#"{"action": "update", "code": "\#(other.code)", "issue_workspace": " SECOND ", "issue_project": "web", "title": "Changed"}"#, in: env.inbox)
        let summary = env.importer.importPending(into: env.context)

        #expect(summary.updated == 1 && summary.failed == 0)
        #expect(other.title == "Changed")
        #expect(mine.title == "T")
    }

    @Test func deleteNamingTheIssueRemovesOnlyThatTwin() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, other) = try seedTwins(env)

        try write(#"{"action": "delete", "code": "\#(other.code)", "workspace": "Second", "project": "Web"}"#, in: env.inbox)
        let summary = env.importer.importPending(into: env.context)

        #expect(summary.deleted == 1 && summary.failed == 0)
        #expect(try issues(env.context).map(\.persistentModelID) == [mine.persistentModelID])
    }

    /// An order without the keys is what gets written while a code is still unique:
    /// if a twin appears before it is applied, it must change nothing.
    @Test func updateOrDeleteWithoutNamingATwinChangesNothing() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, other) = try seedTwins(env)

        try write(#"{"action": "update", "code": "\#(mine.code)", "title": "Changed"}"#, named: "update.json", in: env.inbox)
        try write(#"{"action": "delete", "code": "\#(mine.code)"}"#, named: "delete.json", in: env.inbox)
        // In an update "workspace" / "project" are the destination, not which issue.
        try write(#"{"action": "update", "code": "\#(mine.code)", "workspace": "Second", "project": "Web"}"#, named: "move.json", in: env.inbox)

        let summary = env.importer.importPending(into: env.context)

        #expect(summary.failed == 3 && summary.updated == 0 && summary.deleted == 0)
        #expect(files(in: env.importer.failedURL) == ["delete.json", "move.json", "update.json"])
        #expect(try issues(env.context).count == 2)
        #expect(mine.title == "T" && other.title == "T")
        #expect(mine.project?.workspace?.name == "WS")
    }

    @Test func updateCanNameATwinAndMoveIt() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let (mine, other) = try seedTwins(env)
        let target = try seedProject(env, name: "Target")

        try write(#"{"action": "update", "code": "\#(other.code)", "issue_workspace": "Second", "issue_project": "Web", "workspace": "WS", "project": "Target"}"#, in: env.inbox)
        let summary = env.importer.importPending(into: env.context)

        #expect(summary.updated == 1 && summary.failed == 0)
        #expect(other.project?.persistentModelID == target.persistentModelID)
        #expect(mine.project?.name == "Web" && mine.project?.workspace?.name == "WS")
    }

    @Test func importedCommentReachesTheExport() async throws {
        let env = try makeEnv()
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitExportTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: env.inbox)
            try? FileManager.default.removeItem(at: exportDir)
        }
        let target = try addIssue(env, try seedProject(env))
        let exportURL = exportDir.appendingPathComponent("issues.json")
        let sync = InboxSync(importer: env.importer,
                             exporter: IssueSnapshotExporter(exportURL: exportURL),
                             exportDebounce: .milliseconds(150), watchDebounce: 0.1)
        sync.start(context: env.context)
        defer { sync.stop() }

        func comments() -> [[String: String]] {
            guard let data = try? Data(contentsOf: exportURL),
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else { return [] }
            return rows.first?["comments"] as? [[String: String]] ?? []
        }
        #expect(comments().isEmpty)

        let id = UUID()
        try write("""
        {"action": "add_comment", "id": "\(id.uuidString)", "code": "\(target.code)", "text": "[client] hello"}
        """, in: env.inbox)

        #expect(await eventually { comments().count == 1 })
        #expect(comments().first?["id"] == id.uuidString)
        #expect(comments().first?["text"] == "[client] hello")
    }
}
