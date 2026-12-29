import Foundation
import SwiftData
import Testing
@testable import Orbit

/// Project and workspace orders (create/update/delete, move) and Export/structure.json.
/// In-memory container + temp folders only: never touches the real Inbox/Export.
@MainActor
struct StructureOrdersTests {

    // MARK: - Helpers

    private struct Env {
        let container: ModelContainer
        let context: ModelContext
        let inbox: URL
        let importer: InboxImporter
        let ws: Workspace          // "WS"
        let other: Workspace       // "Other"
    }

    private func makeEnv() throws -> Env {
        let config = ModelConfiguration(schema: ContainerFactory.schema,
                                        isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        let context = container.mainContext
        let ws = Workspace(name: "WS")
        let other = Workspace(name: "Other")
        other.createdAt = ws.createdAt.addingTimeInterval(1)
        context.insert(ws); context.insert(other)
        try context.save()
        let inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitStructureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        return Env(container: container, context: context, inbox: inbox, importer: InboxImporter(inboxURL: inbox), ws: ws, other: other)
    }

    /// Writes one order and imports it. Returns the summary.
    @discardableResult
    private func run(_ json: String, _ env: Env) throws -> InboxImporter.Summary {
        try json.write(to: env.inbox.appendingPathComponent("\(UUID().uuidString).json"),
                       atomically: true, encoding: .utf8)
        return env.importer.importPending(into: env.context)
    }

    private func failed(_ env: Env) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(
            atPath: env.inbox.appendingPathComponent("Failed").path)) ?? []).sorted()
    }

    private func pending(_ env: Env) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: env.inbox.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
    }

    private func workspaces(_ env: Env) throws -> [Workspace] {
        try env.context.fetch(FetchDescriptor<Workspace>(sortBy: [SortDescriptor(\.createdAt)]))
    }
    private func projects(_ env: Env) throws -> [Project] {
        try env.context.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.createdAt)]))
    }
    private func issues(_ env: Env) throws -> [Orbit.Issue] {
        try env.context.fetch(FetchDescriptor<Orbit.Issue>())
    }
    private func labels(_ env: Env) throws -> [Orbit.Label] {
        try env.context.fetch(FetchDescriptor<Orbit.Label>())
    }

    @discardableResult
    private func addProject(_ name: String, to ws: Workspace, _ env: Env) throws -> Project {
        let p = Project(name: name)
        p.workspace = ws
        ws.projects = (ws.projects ?? []) + [p]
        env.context.insert(p)
        try env.context.save()
        return p
    }

    @discardableResult
    private func addIssue(_ title: String, to project: Project, labels names: [String] = [], _ env: Env) throws -> Orbit.Issue {
        let i = Orbit.Issue(title: title)
        i.project = project
        i.code = Issue.makeCode(for: project)
        project.issues = (project.issues ?? []) + [i]
        env.context.insert(i)
        for n in names {
            let existing = (project.workspace?.labels ?? []).first { $0.name == n }
            let l = existing ?? Orbit.Label(name: n)
            if existing == nil {
                l.workspace = project.workspace
                project.workspace?.labels = (project.workspace?.labels ?? []) + [l]
                env.context.insert(l)
            }
            i.labels = (i.labels ?? []) + [l]
            l.issues = (l.issues ?? []) + [i]
        }
        try env.context.save()
        return i
    }

    // MARK: - create_workspace

    @Test func createWorkspaceUsesOrderIdAndIsIdempotent() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let id = UUID()
        let json = #"{"action":"create_workspace","name":"  Acme ","details":" d ","accent_hex":"5e9eff","id":"\#(id.uuidString)"}"#

        var s = try run(json, env)
        #expect(s.imported == 1 && s.failed == 0)
        let created = try #require(try workspaces(env).first { $0.id == id })
        #expect(created.name == "Acme")
        #expect(created.details == "d")
        #expect(created.accentHex == "#5E9EFF")
        #expect(pending(env).isEmpty)

        s = try run(json, env)   // replay (crash between save and delete)
        #expect(s.duplicates == 1 && s.failed == 0)
        #expect(try workspaces(env).count == 3)
    }

    @Test func createWorkspaceRejectsDuplicateEmptyAndBadColor() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        #expect(try run(#"{"action":"create_workspace","name":"  wS ","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"create_workspace","name":"   ","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"create_workspace","name":"X","accent_hex":"nope","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try workspaces(env).count == 2)
        #expect(failed(env).count == 3)
    }

    // MARK: - update_workspace

    @Test func updateWorkspaceChangesOnlyPresentKeys() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        env.other.details = "keep"
        try env.context.save()

        #expect(try run(#"{"action":"update_workspace","workspace":" other ","name":"Renamed","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(env.other.name == "Renamed" && env.other.details == "keep")

        #expect(try run(##"{"action":"update_workspace","workspace":"renamed","accent_hex":"#abcdef","details":"new","id":"\##(UUID().uuidString)"}"##, env).updated == 1)
        #expect(env.other.name == "Renamed" && env.other.accentHex == "#ABCDEF" && env.other.details == "new")

        // Case-only rename of itself is allowed.
        #expect(try run(#"{"action":"update_workspace","workspace":"Renamed","name":"RENAMED","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(env.other.name == "RENAMED")
    }

    @Test func updateWorkspaceErrors() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        #expect(try run(#"{"action":"update_workspace","workspace":"Other","name":"ws","id":"\#(UUID().uuidString)"}"#, env).failed == 1)   // duplicate
        #expect(try run(#"{"action":"update_workspace","workspace":"Nope","name":"Z","id":"\#(UUID().uuidString)"}"#, env).failed == 1)    // unknown
        #expect(try run(#"{"action":"update_workspace","workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).failed == 1)               // no changes
        #expect(try run(#"{"action":"update_workspace","workspace":"Other","name":"  ","id":"\#(UUID().uuidString)"}"#, env).failed == 1)  // empty
        #expect(env.other.name == "Other")
        #expect(failed(env).count == 4)
    }

    // MARK: - create_project / update_project

    @Test func createProjectUsesOrderIdAndIsIdempotent() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let id = UUID()
        let json = #"{"action":"create_project","name":" Alpha ","workspace":"other","details":"d","id":"\#(id.uuidString)"}"#
        #expect(try run(json, env).imported == 1)
        let p = try #require(try projects(env).first { $0.id == id })
        #expect(p.name == "Alpha" && p.details == "d" && p.workspace?.persistentModelID == env.other.persistentModelID)
        #expect(env.other.unwrappedProjects.count == 1)

        #expect(try run(json, env).duplicates == 1)
        #expect(try projects(env).count == 1)
    }

    @Test func projectNamesAreUniquePerWorkspaceOnly() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        try addProject("Alpha", to: env.ws, env)
        let beta = try addProject("Beta", to: env.other, env)
        let betaWS = try addProject("Beta2", to: env.ws, env)

        // Same name in ANOTHER workspace is fine (create), even with a different case.
        #expect(try run(#"{"action":"create_project","name":" ALPHA","workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).imported == 1)
        // Duplicate inside the same workspace is rejected, case-insensitive and trimmed.
        #expect(try run(#"{"action":"create_project","name":" alpha ","workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        // Rename onto a name used in the SAME workspace: rejected.
        #expect(try run(#"{"action":"update_project","project":"Beta2","name":"alpha","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(betaWS.name == "Beta2")
        // Rename onto a name used only in ANOTHER workspace: fine.
        #expect(try run(#"{"action":"update_project","project":"Beta2","name":"Beta","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(betaWS.name == "Beta" && beta.name == "Beta")
        #expect(try projects(env).count == 4)

        // unknown workspace / project, empty workspace
        #expect(try run(#"{"action":"create_project","name":"Z","workspace":"Nope","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"create_project","name":"Z","workspace":" ","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"update_project","project":"Nope","name":"Z","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        // no-op update ("Alpha" exists in both workspaces, so qualify it)
        #expect(try run(#"{"action":"update_project","project":"Alpha","workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(failed(env).count == 6)
    }

    @Test func moveIntoWorkspaceThatAlreadyHasTheNameIsRejected() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let a = try addProject("Alpha", to: env.ws, env)
        try addProject("alpha", to: env.other, env)

        // "Alpha" is ambiguous without workspace; with it, the move hits the duplicate in Other.
        #expect(try run(#"{"action":"update_project","project":"Alpha","workspace":"WS","move_to_workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(a.workspace?.persistentModelID == env.ws.persistentModelID)
        // Move + rename in one order: the NEW name is what must be free in the destination.
        #expect(try run(#"{"action":"update_project","project":"Alpha","workspace":"WS","name":"Alpha Two","move_to_workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(a.name == "Alpha Two" && a.workspace?.persistentModelID == env.other.persistentModelID)
        #expect(failed(env).count == 1)
        let msg = InboxImporter.ImportError.duplicateProjectName("alpha", workspace: "Other").errorDescription
        #expect(msg?.contains("workspace \"Other\" already has a project named \"alpha\"") == true)
    }

    @Test func ambiguousProjectLookupsNeedTheWorkspaceKey() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let inWS = try addProject("Dup", to: env.ws, env)
        let inOther = try addProject("dup", to: env.other, env)   // legit now: different workspaces
        // Without workspace: ambiguous.
        #expect(try run(#"{"action":"update_project","project":"DUP","details":"x","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"delete_project","project":"dup","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try projects(env).count == 2 && inWS.details == "" && inOther.details == "")
        // Unknown workspace, and a project that is not in that workspace.
        #expect(try run(#"{"action":"delete_project","project":"dup","workspace":"Nope","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"delete_project","project":"Other Thing","workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        // With workspace: works, and only touches that one.
        #expect(try run(#"{"action":"update_project","project":"DUP","workspace":" other ","details":"x","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(inOther.details == "x" && inWS.details == "")
        #expect(try run(#"{"action":"delete_project","project":"dup","workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).deleted == 1)
        #expect(try projects(env).map(\.name) == ["dup"])
        // Now it is unique again: no workspace needed.
        #expect(try run(#"{"action":"delete_project","project":"Dup","id":"\#(UUID().uuidString)"}"#, env).deleted == 1)
        #expect(try projects(env).isEmpty)
    }

    @Test func ambiguousWorkspaceNameFailsProjectLookup() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let twin = Workspace(name: "ws")   // legacy duplicate workspace name
        twin.createdAt = env.ws.createdAt.addingTimeInterval(2)
        env.context.insert(twin)
        try env.context.save()
        try addProject("P", to: env.ws, env)
        #expect(try run(#"{"action":"delete_project","project":"P","workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try projects(env).count == 1)
    }

    @Test func updateProjectRenamesAndKeepsOldCodes() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.ws, env)
        let i = try addIssue("t", to: p, env)
        #expect(i.code == "ALP-1")

        #expect(try run(#"{"action":"update_project","project":"alpha","name":"Gamma","details":" desc ","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(p.name == "Gamma" && p.details == "desc")
        #expect(i.code == "ALP-1")   // old codes are not rewritten
    }

    @Test func moveProjectReResolvesLabelsInDestination() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.ws, env)
        let i1 = try addIssue("one", to: p, labels: ["bug", "api"], env)
        let i2 = try addIssue("two", to: p, labels: ["bug"], env)
        // Destination already has "Bug" (different case) but not "api".
        let existing = Orbit.Label(name: "Bug")
        existing.workspace = env.other
        env.other.labels = [existing]
        env.context.insert(existing)
        try env.context.save()

        var movedCalls = 0
        env.importer.didMoveProject = { _ in movedCalls += 1 }
        #expect(try run(#"{"action":"update_project","project":"Alpha","move_to_workspace":" OTHER ","id":"\#(UUID().uuidString)"}"#, env).updated == 1)

        #expect(movedCalls == 1)
        #expect(p.workspace?.persistentModelID == env.other.persistentModelID)
        #expect(env.other.unwrappedProjects.map(\.name) == ["Alpha"])
        #expect(env.ws.unwrappedProjects.isEmpty)
        // "bug" re-mapped onto the existing "Bug"; "api" created in the destination.
        let destNames = Set(env.other.unwrappedLabels.map(\.name))
        #expect(destNames == ["Bug", "api"])
        #expect(i1.unwrappedLabels.map(\.name).sorted() == ["Bug", "api"])
        #expect(i2.unwrappedLabels.map(\.name) == ["Bug"])
        for l in i1.unwrappedLabels + i2.unwrappedLabels {
            #expect(l.workspace?.persistentModelID == env.other.persistentModelID)
        }
        #expect(i1.code == "ALP-1")
    }

    /// Moving back links the very labels the issues had before the first move.
    /// Twenty of them, because the loss this guards against was random per label.
    @Test func movingAProjectAwayAndBackKeepsItsLabels() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.ws, env)
        let names = (10..<30).map { "l\($0)" }
        let i = try addIssue("one", to: p, labels: names, env)

        for _ in 0..<5 {
            for destination in ["Other", "WS"] {
                #expect(try run(#"{"action":"update_project","project":"Alpha","move_to_workspace":"\#(destination)","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
            }
            #expect(i.unwrappedLabels.map(\.name) == names)
        }

        #expect(i.unwrappedLabels.allSatisfy { $0.workspace?.persistentModelID == env.ws.persistentModelID })
    }

    @Test func moveToSameWorkspaceChangesNothingElseAndFiresNoHook() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.ws, env)
        var calls = 0
        env.importer.didMoveProject = { _ in calls += 1 }
        #expect(try run(#"{"action":"update_project","project":"Alpha","move_to_workspace":"WS","id":"\#(UUID().uuidString)"}"#, env).updated == 1)
        #expect(calls == 0 && p.workspace?.persistentModelID == env.ws.persistentModelID)
        #expect(try run(#"{"action":"update_project","project":"Alpha","move_to_workspace":"Nope","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
    }

    // MARK: - delete_project

    @Test func deleteProjectCascadesIssues() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let a = try addProject("Alpha", to: env.ws, env)
        let b = try addProject("Beta", to: env.ws, env)
        try addIssue("a1", to: a, labels: ["x"], env)
        try addIssue("a2", to: a, env)
        try addIssue("b1", to: b, labels: ["x"], env)

        var hooked: [String] = []
        env.importer.willDeleteProject = { hooked.append($0.name) }
        #expect(try run(#"{"action":"delete_project","project":" ALPHA","id":"\#(UUID().uuidString)"}"#, env).deleted == 1)

        #expect(hooked == ["Alpha"])
        #expect(try projects(env).map(\.name) == ["Beta"])
        #expect(try issues(env).map(\.title) == ["b1"])
        #expect(try labels(env).count == 1)   // the label stays (belongs to the workspace)
        #expect(try run(#"{"action":"delete_project","project":"Alpha","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
    }

    // MARK: - delete_workspace

    @Test func deleteWorkspaceRequiresForceWhenNotEmpty() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.other, env)
        try addIssue("a1", to: p, labels: ["x"], env)

        #expect(try run(#"{"action":"delete_workspace","workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try run(#"{"action":"delete_workspace","workspace":"Other","force":false,"id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try workspaces(env).count == 2 && (try issues(env).count) == 1)

        var hooked: [String] = []
        env.importer.willDeleteWorkspace = { hooked.append($0.name) }
        #expect(try run(#"{"action":"delete_workspace","workspace":"other","force":true,"id":"\#(UUID().uuidString)"}"#, env).deleted == 1)
        #expect(hooked == ["Other"])
        #expect(try workspaces(env).map(\.name) == ["WS"])
        #expect(try projects(env).isEmpty && (try issues(env).isEmpty) && (try labels(env).isEmpty))
    }

    @Test func deleteEmptyWorkspaceNeedsNoForceButLastOneIsProtected() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        #expect(try run(#"{"action":"delete_workspace","workspace":"Other","id":"\#(UUID().uuidString)"}"#, env).deleted == 1)
        #expect(try workspaces(env).map(\.name) == ["WS"])
        // last one: refused even with force
        #expect(try run(#"{"action":"delete_workspace","workspace":"WS","force":true,"id":"\#(UUID().uuidString)"}"#, env).failed == 1)
        #expect(try workspaces(env).count == 1)
        #expect(failed(env).count == 1)
    }

    // MARK: - Errors have clear messages

    @Test func errorDescriptions() {
        typealias E = InboxImporter.ImportError
        #expect(E.lastWorkspace.errorDescription == "cannot delete the last workspace")
        #expect(E.unknownWorkspace("A").errorDescription == "no workspace named \"A\"")
        #expect(E.workspaceNotEmpty(name: "A", projects: 2).errorDescription?.contains("force") == true)
        #expect(E.duplicateProjectName("P", workspace: "W").errorDescription == "workspace \"W\" already has a project named \"P\" (project names are unique within a workspace, not across workspaces)")
    }

    // MARK: - structure.json

    @Test func structureSnapshotContent() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        env.ws.details = "main"; env.ws.accentHex = "#5E9EFF"
        let a = try addProject("Fast Lane", to: env.ws, env)
        a.details = "d"
        try addIssue("1", to: a, env); try addIssue("2", to: a, env)
        let b = try addProject("--", to: env.other, env)   // no alphanumerics → "ISS"
        b.createdAt = a.createdAt.addingTimeInterval(5)
        try env.context.save()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrbitStructureExport-\(UUID().uuidString)/structure.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let exporter = StructureSnapshotExporter(exportURL: url)
        #expect(exporter.export(from: env.context))
        #expect(!exporter.export(from: env.context))   // unchanged: no rewrite

        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(root.keys) == ["workspaces"])
        let list = try #require(root["workspaces"] as? [[String: Any]])
        #expect(list.map { $0["name"] as? String } == ["WS", "Other"])
        let first = list[0]
        #expect(Set(first.keys) == ["id", "name", "details", "accent_hex", "created_at", "projects"])
        #expect(first["id"] as? String == env.ws.id.uuidString)
        #expect(first["accent_hex"] as? String == "#5E9EFF")
        let p0 = try #require((first["projects"] as? [[String: Any]])?.first)
        #expect(Set(p0.keys) == ["id", "name", "details", "created_at", "issue_count", "code_prefix"])
        #expect(p0["issue_count"] as? Int == 2)
        #expect(p0["code_prefix"] as? String == "FAS")
        let p1 = try #require((list[1]["projects"] as? [[String: Any]])?.first)
        #expect(p1["code_prefix"] as? String == "ISS" && p1["issue_count"] as? Int == 0)

        // Changing something rewrites the file; the temp file never stays behind.
        a.name = "Zeta"
        try env.context.save()
        #expect(exporter.export(from: env.context))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(leftovers == ["structure.json"])
    }

    @Test func structureCountsOnlyLiveIssuesAndSkipsDeletedProjects() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let a = try addProject("Alpha", to: env.ws, env)
        try addProject("Beta", to: env.ws, env)
        try addIssue("1", to: a, env)
        let data1 = try StructureSnapshotExporter.snapshotData(from: env.context)
        let json1 = try #require(try JSONSerialization.jsonObject(with: data1) as? [String: Any])
        #expect(((json1["workspaces"] as? [[String: Any]])?[0]["projects"] as? [[String: Any]])?.count == 2)

        try run(#"{"action":"delete_project","project":"Beta","id":"\#(UUID().uuidString)"}"#, env)
        let json2 = try #require(try JSONSerialization.jsonObject(with: try StructureSnapshotExporter.snapshotData(from: env.context)) as? [String: Any])
        let projs = try #require((json2["workspaces"] as? [[String: Any]])?[0]["projects"] as? [[String: Any]])
        #expect(projs.map { $0["name"] as? String } == ["Alpha"] && projs[0]["issue_count"] as? Int == 1)
    }

    // MARK: - Regression: held models after an importer delete

    @Test func heldProjectsAreFilteredAndSelectionClearedAfterProjectDelete() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let a = try addProject("Alpha", to: env.ws, env)
        let b = try addProject("Beta", to: env.ws, env)
        let issue = try addIssue("a1", to: a, env)

        let selection = Selection()
        env.importer.willDeleteProject = { selection.projectWillBeDeleted($0) }
        selection.selectedProject = a
        selection.selectedIssue = issue
        let heldProjects = [a, b]
        let heldIssues = [issue]

        try run(#"{"action":"delete_project","project":"Alpha","id":"\#(UUID().uuidString)"}"#, env)

        #expect(selection.selectedProject == nil && selection.selectedIssue == nil)
        #expect(!a.isLive && b.isLive && !issue.isLive)
        #expect(heldProjects.live.map(\.name) == ["Beta"])
        #expect(heldIssues.live.isEmpty)
        #expect(env.ws.unwrappedProjects.map(\.name) == ["Beta"])
        // Safety net: a selection that still holds a dead model is dropped.
        selection.dropDeadReferences()
        #expect(selection.selectedProject == nil)
    }

    @Test func heldWorkspaceModelsAreFilteredAndSelectionClearedAfterWorkspaceDelete() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.other, env)
        let issue = try addIssue("a1", to: p, labels: ["x"], env)
        let view = SavedView(name: "v")
        view.workspace = env.other
        env.other.savedViews = [view]
        env.context.insert(view)
        try env.context.save()

        let selection = Selection()
        env.importer.willDeleteWorkspace = { selection.workspaceWillBeDeleted($0) }
        selection.selectedSavedView = view
        selection.selectedIssue = issue
        let heldWorkspaces = [env.ws, env.other]
        let heldViews = [view]
        let heldLabels = env.other.unwrappedLabels

        try run(#"{"action":"delete_workspace","workspace":"Other","force":true,"id":"\#(UUID().uuidString)"}"#, env)

        #expect(selection.selectedSavedView == nil && selection.selectedIssue == nil && selection.selectedProject == nil)
        #expect(heldWorkspaces.live.map(\.name) == ["WS"])
        #expect(heldViews.live.isEmpty && heldLabels.live.isEmpty)
        #expect(!p.isLive && !env.other.isLive)
    }

    @Test func selectedProjectOfDeletedWorkspaceIsCleared() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let p = try addProject("Alpha", to: env.other, env)
        let selection = Selection()
        env.importer.willDeleteWorkspace = { selection.workspaceWillBeDeleted($0) }
        selection.selectedProject = p
        try run(#"{"action":"delete_workspace","workspace":"Other","force":true,"id":"\#(UUID().uuidString)"}"#, env)
        #expect(selection.selectedProject == nil)
    }

    // MARK: - InboxSync wiring

    @Test func syncWritesStructureNextToIssuesExport() throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.inbox) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OrbitSyncStruct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sync = InboxSync(importer: env.importer,
                             exporter: IssueSnapshotExporter(exportURL: dir.appendingPathComponent("issues.json")),
                             exportDebounce: .milliseconds(10), watchDebounce: 0.05)
        #expect(sync.structureExporter.exportURL == dir.appendingPathComponent("structure.json"))
        try run(#"{"action":"create_workspace","name":"Fresh","id":"\#(UUID().uuidString)"}"#, env)
        sync.structureExporter.export(from: env.context)
        let text = try String(contentsOf: dir.appendingPathComponent("structure.json"), encoding: .utf8)
        #expect(text.contains("\"Fresh\""))
    }
}
