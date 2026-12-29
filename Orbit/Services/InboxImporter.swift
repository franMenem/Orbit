import Foundation
import SwiftData
import SwiftUI
import os

/// Applies to SwiftData the commands that Orbit's local API (orbit_api) leaves
/// as JSON files in `~/Library/Application Support/Orbit/Inbox/`.
///
/// Each file has an optional `"action"`: `create` (default if missing),
/// `update`, `delete` or `add_comment`. Files are processed from oldest to newest,
/// so a create followed by an update on the same issue is applied in order.
///
/// Per-file contract:
///  - The file is decoded, the command is applied (create = same as
///    `NewIssueSheet.create()`; update = fields present; delete = same as
///    `IssueListView.deleteSelected()`; add_comment = same as submitting a comment
///    in `IssueDetailView`, text only), `save()` is called, and ONLY after a
///    successful save is the file deleted.
///  - If the file is invalid or the import fails, it is moved to `Inbox/Failed/`
///    and the error is logged. One bad file doesn't stop the others.
///  - If no workspace exists yet (first launch, before the seed)
///    the file is left untouched in the Inbox and retried on the next
///    activation; this is not an error in the file.
final class InboxImporter {

    // MARK: - Types

    struct Summary: Equatable {
        var imported = 0
        var failed = 0
        /// Left in the Inbox to retry later (e.g. no workspace yet).
        var deferred = 0
        /// Already imported (same id): only the file was deleted.
        var duplicates = 0
        var updated = 0
        var deleted = 0
    }

    enum ImportError: LocalizedError {
        case emptyTitle
        case emptyComment
        case emptyProjectName
        case invalidDueDate(String)
        case noWorkspace
        case invalidAction(String)
        case emptyCode
        case unknownCode(String)
        case ambiguousCode(String)
        case projectWithoutWorkspace
        // Project / workspace orders
        case emptyWorkspaceName
        case invalidAccentHex(String)
        case unknownWorkspace(String)
        case ambiguousWorkspace(String)
        case unknownProject(String, workspace: String?)
        case ambiguousProject(String, workspaces: [String])
        case workspaceWithoutProject
        case duplicateWorkspaceName(String)
        case duplicateProjectName(String, workspace: String)
        case lastWorkspace
        case workspaceNotEmpty(name: String, projects: Int)
        case noChanges

        var errorDescription: String? {
            switch self {
            case .emptyTitle:               "empty title"
            case .emptyComment:             "empty comment text"
            case .emptyProjectName:         "empty project"
            case .invalidDueDate(let s):    "invalid due_date: \(s)"
            case .noWorkspace:              "there is no workspace yet, so no project can be resolved (Orbit has not finished its first-launch setup); the order stays in the Inbox and is retried later"
            case .invalidAction(let a):     "invalid action: \(a)"
            case .emptyCode:                "empty code"
            case .unknownCode(let c):       "no issue exists with code \(c)"
            case .ambiguousCode(let c):     "more than one issue has code \(c)"
            case .projectWithoutWorkspace:  "the project has no workspace (labels cannot be resolved)"
            case .emptyWorkspaceName:       "empty workspace name"
            case .invalidAccentHex(let h):  "invalid accent_hex: \(h) (expected \"\" or #RRGGBB)"
            case .unknownWorkspace(let n):  "no workspace named \"\(n)\""
            case .ambiguousWorkspace(let n): "more than one workspace is named \"\(n)\""
            case .unknownProject(let n, let w):
                if let w {
                    "workspace \"\(w)\" has no project named \"\(n)\" (projects are only created with create_project)"
                } else {
                    "no project named \"\(n)\" in any workspace (projects are only created with create_project)"
                }
            case .ambiguousProject(let n, let ws):
                "project name \"\(n)\" exists in more than one workspace (\(ws.map { "\"\($0)\"" }.joined(separator: ", "))); pass \"workspace\" with the workspace name to say which one"
            case .workspaceWithoutProject: "\"workspace\" only qualifies a \"project\"; pass \"project\" too, or remove \"workspace\""
            case .duplicateWorkspaceName(let n): "a workspace named \"\(n)\" already exists"
            case .duplicateProjectName(let n, let w): "workspace \"\(w)\" already has a project named \"\(n)\" (project names are unique within a workspace, not across workspaces)"
            case .lastWorkspace:            "cannot delete the last workspace"
            case .workspaceNotEmpty(let n, let c): "workspace \"\(n)\" still has \(c) project(s); pass \"force\": true to delete it together with its projects and issues"
            case .noChanges:                "the update has no changes (no field to update)"
            }
        }
    }

    enum Action: String {
        case create, update, delete
        case addComment      = "add_comment"
        case createWorkspace = "create_workspace"
        case updateWorkspace = "update_workspace"
        case deleteWorkspace = "delete_workspace"
        case createProject   = "create_project"
        case updateProject   = "update_project"
        case deleteProject   = "delete_project"
    }

    /// Shape of a `create` JSON. Unknown `status`/`priority` values make
    /// the decode fail (the file goes to Failed/).
    struct Payload: Decodable {
        let id: UUID?
        let title: String
        let project: String
        let workspace: String?
        let details: String
        let solution: String
        let status: IssueStatus
        let priority: IssuePriority
        let dueDate: String?
        let labels: [String]

        enum CodingKeys: String, CodingKey {
            case id, title, project, workspace, details, solution, status, priority, labels
            case dueDate = "due_date"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            project = try c.decode(String.self, forKey: .project)
            workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
            details = try c.decodeIfPresent(String.self, forKey: .details) ?? ""
            solution = try c.decodeIfPresent(String.self, forKey: .solution) ?? ""
            status = try c.decodeIfPresent(IssueStatus.self, forKey: .status) ?? .backlog
            priority = try c.decodeIfPresent(IssuePriority.self, forKey: .priority) ?? .none
            dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
            labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        }
    }

    /// Shape of an `update` JSON: only the keys present are changed
    /// (a key with `null` counts as absent, except `due_date`, where
    /// `null` clears the date).
    struct UpdatePayload: Decodable {
        enum DueDate: Equatable { case unchanged, clear, set(String) }

        let code: String
        let title: String?
        let details: String?
        let solution: String?
        let status: IssueStatus?
        let priority: IssuePriority?
        let dueDate: DueDate
        let labels: [String]?
        let project: String?
        /// Qualifies `project` (the target project's workspace); only valid with `project`.
        let workspace: String?
        /// Which issue the order is for, when several share `code`. Unlike
        /// `workspace` / `project`, they say where the issue is now.
        let issueWorkspace: String?
        let issueProject: String?

        enum CodingKeys: String, CodingKey {
            case code, title, details, solution, status, priority, labels, project, workspace
            case dueDate = "due_date"
            case issueWorkspace = "issue_workspace"
            case issueProject = "issue_project"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = try c.decode(String.self, forKey: .code)
            title = try c.decodeIfPresent(String.self, forKey: .title)
            details = try c.decodeIfPresent(String.self, forKey: .details)
            solution = try c.decodeIfPresent(String.self, forKey: .solution)
            status = try c.decodeIfPresent(IssueStatus.self, forKey: .status)
            priority = try c.decodeIfPresent(IssuePriority.self, forKey: .priority)
            labels = try c.decodeIfPresent([String].self, forKey: .labels)
            project = try c.decodeIfPresent(String.self, forKey: .project)
            workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
            issueWorkspace = try c.decodeIfPresent(String.self, forKey: .issueWorkspace)
            issueProject = try c.decodeIfPresent(String.self, forKey: .issueProject)
            if c.contains(.dueDate) {
                dueDate = try c.decodeNil(forKey: .dueDate) ? .clear : .set(try c.decode(String.self, forKey: .dueDate))
            } else {
                dueDate = .unchanged
            }
        }
    }

    /// Shape of a `delete` JSON. `workspace` / `project` tell apart issues that
    /// share a code.
    struct DeletePayload: Decodable {
        let code: String
        let workspace: String?
        let project: String?
    }

    /// Shape of an `add_comment` JSON. `id` becomes the comment's id (idempotency);
    /// `workspace` / `project` tell apart issues that share a code.
    struct AddCommentPayload: Decodable {
        let id: UUID?
        let code: String
        let workspace: String?
        let project: String?
        let text: String
    }

    private struct ActionProbe: Decodable {
        let action: String?
    }

    // MARK: - Properties

    static let logger = Logger(subsystem: "com.fran.Orbit", category: "InboxImporter")

    /// `~/Library/Application Support/Orbit/Inbox` — the app is NOT sandboxed,
    /// so `homeDirectoryForCurrentUser` is the real home (the same one the API uses).
    static var defaultInboxURL: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orbit/Inbox", isDirectory: true)
        #else
        // iOS has no shared home directory: use the app's own Application Support.
        ContainerFactory.dedicatedStoreURL().deletingLastPathComponent()
            .appendingPathComponent("Inbox", isDirectory: true)
        #endif
    }

    /// The OrbitTests target uses the app as its test host: on launch, the UI must NOT
    /// import from the real Inbox or touch the real store during tests.
    static var isRunningUnderTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    let inboxURL: URL
    var failedURL: URL { inboxURL.appendingPathComponent("Failed", isDirectory: true) }

    /// Guard against a double import (launch + scenePhase .active almost together).
    /// Everything runs on the main actor and the import is synchronous, so a Bool is enough.
    private var isImporting = false

    /// Called right before an issue is deleted by a `delete` command, so
    /// the UI can drop references (e.g. `selection.selectedIssue`).
    var willDeleteIssue: ((Issue) -> Void)?

    /// Called right before a project is deleted by a `delete_project` order
    /// (its issues go with it), so the UI can drop references to it.
    var willDeleteProject: ((Project) -> Void)?

    /// Called right before a workspace is deleted by a `delete_workspace` order
    /// (its projects, issues, labels and saved views go with it).
    var willDeleteWorkspace: ((Workspace) -> Void)?

    /// Called after `update_project` moved a project to another workspace
    /// (labels of its issues were re-resolved in the destination), so views can
    /// reset state tied to the old workspace's labels.
    var didMoveProject: ((Project) -> Void)?

    init(inboxURL: URL = InboxImporter.defaultInboxURL) {
        self.inboxURL = inboxURL
    }

    // MARK: - Import

    @discardableResult
    func importPending(into context: ModelContext) -> Summary {
        var summary = Summary()
        guard !isImporting else { return summary }
        isImporting = true
        defer { isImporting = false }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: inboxURL.path, isDirectory: &isDir), isDir.boolValue else {
            return summary   // no folder = nothing to do
        }

        let files: [URL]
        do {
            files = try pendingFiles()
        } catch {
            Self.logger.error("Could not list the Inbox: \(error.localizedDescription, privacy: .public)")
            return summary
        }

        for file in files {
            do {
                let outcome = try importFile(file, into: context)
                try fm.removeItem(at: file)   // only after a successful save
                switch outcome {
                case .imported:  summary.imported += 1
                case .duplicate: summary.duplicates += 1
                case .updated:   summary.updated += 1
                case .deleted:   summary.deleted += 1
                }
            } catch ImportError.noWorkspace {
                summary.deferred += 1
                Self.logger.notice("Import deferred (no workspace): \(file.lastPathComponent, privacy: .public)")
            } catch {
                summary.failed += 1
                Self.logger.error("Failed \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                moveToFailed(file)
            }
        }
        return summary
    }

    // MARK: - Private

    enum Outcome { case imported, duplicate, updated, deleted }

    /// Regular `*.json` files in the Inbox (no subfolders like Failed/), oldest first.
    private func pendingFiles() throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: inboxURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        return urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a == b ? $0.lastPathComponent < $1.lastPathComponent : a < b
            }
    }

    private func importFile(_ file: URL, into context: ModelContext) throws -> Outcome {
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        let rawAction = try decoder.decode(ActionProbe.self, from: data).action
        let action: Action
        if let rawAction {
            guard let parsed = Action(rawValue: rawAction) else { throw ImportError.invalidAction(rawAction) }
            action = parsed
        } else {
            action = .create
        }
        switch action {
        case .create:
            return try create(try decoder.decode(Payload.self, from: data), into: context)
        case .update:
            return try update(try decoder.decode(UpdatePayload.self, from: data), in: context)
        case .delete:
            return try delete(try decoder.decode(DeletePayload.self, from: data), in: context)
        case .addComment:
            return try addComment(try decoder.decode(AddCommentPayload.self, from: data), in: context)
        case .createWorkspace:
            return try createWorkspace(try decoder.decode(CreateWorkspacePayload.self, from: data), in: context)
        case .updateWorkspace:
            return try updateWorkspace(try decoder.decode(UpdateWorkspacePayload.self, from: data), in: context)
        case .deleteWorkspace:
            return try deleteWorkspace(try decoder.decode(DeleteWorkspacePayload.self, from: data), in: context)
        case .createProject:
            return try createProject(try decoder.decode(CreateProjectPayload.self, from: data), in: context)
        case .updateProject:
            return try updateProject(try decoder.decode(UpdateProjectPayload.self, from: data), in: context)
        case .deleteProject:
            return try deleteProject(try decoder.decode(DeleteProjectPayload.self, from: data), in: context)
        }
    }

    // MARK: - create

    private func create(_ payload: Payload, into context: ModelContext) throws -> Outcome {

        let title = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = payload.project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ImportError.emptyTitle }
        guard !projectName.isEmpty else { throw ImportError.emptyProjectName }
        let dueDate = try payload.dueDate.map(Self.parseLocalDate)

        // Idempotency: if it was already imported (e.g. crash between save and delete), don't duplicate.
        if let id = payload.id {
            let existing = try context.fetchCount(FetchDescriptor<Issue>(predicate: #Predicate { $0.id == id }))
            if existing > 0 { return .duplicate }
        }

        let project = try resolveProject(named: projectName, workspace: payload.workspace, in: context)

        // Same path as NewIssueSheet.create().
        let issue = Issue(title: title)
        if let id = payload.id { issue.id = id }
        issue.details  = payload.details.trimmingCharacters(in: .whitespaces)
        issue.solution = payload.solution.trimmingCharacters(in: .whitespaces)
        issue.status   = payload.status
        issue.priority = payload.priority
        issue.dueDate  = dueDate
        issue.project  = project
        issue.code     = Issue.makeCode(for: project)
        if project.issues == nil { project.issues = [] }
        project.issues?.append(issue)
        context.insert(issue)

        var createdLabels: [Orbit.Label] = []
        do {
            if !payload.labels.isEmpty {
                guard let workspace = project.workspace else { throw ImportError.projectWithoutWorkspace }
                let (labels, created) = resolveLabels(named: payload.labels, in: workspace, context: context)
                createdLabels = created
                link(labels, to: issue)
            }
            try context.save()
        } catch {
            // Undo only our own changes (no global rollback: don't overwrite the user's changes).
            unlinkAllLabels(of: issue)
            context.delete(issue)
            createdLabels.forEach { context.delete($0) }
            throw error
        }
        return .imported
    }

    // MARK: - update

    private func update(_ p: UpdatePayload, in context: ModelContext) throws -> Outcome {
        let issue = try findIssue(code: p.code, workspace: p.issueWorkspace,
                                  project: p.issueProject, in: context)

        // Validate everything BEFORE mutating anything.
        let title = try p.title.map { raw -> String in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { throw ImportError.emptyTitle }
            return t
        }
        let projectName = try p.project.map { raw -> String in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { throw ImportError.emptyProjectName }
            return t
        }
        if p.workspace != nil, projectName == nil { throw ImportError.workspaceWithoutProject }
        var newDueDate: Date??   // nil = unchanged; .some(nil) = clear
        switch p.dueDate {
        case .unchanged:      newDueDate = nil
        case .clear:          newDueDate = .some(nil)
        case .set(let s):     newDueDate = .some(try Self.parseLocalDate(s))
        }

        // Previous state, to undo only our own changes if the save fails.
        let old = (title: issue.title, details: issue.details, solution: issue.solution,
                   status: issue.status, priority: issue.priority, dueDate: issue.dueDate,
                   updatedAt: issue.updatedAt, project: issue.project, labels: issue.labels ?? [])
        var createdLabels: [Orbit.Label] = []

        do {
            var targetProject = issue.project
            if let projectName {
                targetProject = try resolveProject(named: projectName, workspace: p.workspace, in: context)
            }
            let movedProject = targetProject.map { $0.persistentModelID } != issue.project.map { $0.persistentModelID }
            let workspaceChanged = movedProject
                && targetProject?.workspace?.persistentModelID != issue.project?.workspace?.persistentModelID

            if let title { issue.title = title }
            if let d = p.details { issue.details = d.trimmingCharacters(in: .whitespaces) }
            if let s = p.solution { issue.solution = s.trimmingCharacters(in: .whitespaces) }
            if let s = p.status { issue.status = s }
            if let pr = p.priority { issue.priority = pr }
            if let dd = newDueDate { issue.dueDate = dd }

            // Moving to another project keeps the `code` (see report: codes
            // are not renumbered, just like when renaming a project in the UI).
            if movedProject, let target = targetProject {
                issue.project = target
                if target.issues == nil { target.issues = [] }
                target.issues?.append(issue)
                old.project?.issues?.removeAll { $0.persistentModelID == issue.persistentModelID }
            }

            // Labels: `labels` replaces the whole set. If the workspace
            // changed and no `labels` came in, they are re-resolved by name in the
            // new workspace (labels are per workspace).
            let labelNames: [String]?
            if let names = p.labels {
                labelNames = names
            } else if workspaceChanged {
                labelNames = old.labels.map(\.name)
            } else {
                labelNames = nil
            }
            if let names = labelNames {
                guard let workspace = targetProject?.workspace else { throw ImportError.projectWithoutWorkspace }
                let (labels, created) = resolveLabels(named: names, in: workspace, context: context)
                createdLabels = created
                unlinkAllLabels(of: issue)
                link(labels, to: issue)
            }

            issue.updatedAt = .now   // same as IssueDetailView.save()
            try context.save()
        } catch {
            issue.title = old.title; issue.details = old.details; issue.solution = old.solution
            issue.status = old.status; issue.priority = old.priority; issue.dueDate = old.dueDate
            issue.updatedAt = old.updatedAt
            if issue.project?.persistentModelID != old.project?.persistentModelID {
                issue.project?.issues?.removeAll { $0.persistentModelID == issue.persistentModelID }
                issue.project = old.project
                if let op = old.project, !(op.issues ?? []).contains(where: { $0.persistentModelID == issue.persistentModelID }) {
                    op.issues?.append(issue)
                }
            }
            unlinkAllLabels(of: issue)
            link(old.labels, to: issue)
            createdLabels.forEach { context.delete($0) }
            throw error
        }
        return .updated
    }

    // MARK: - delete

    /// Same path as `IssueListView.deleteSelected()`: the label
    /// references are released (deleteRule .nullify) and the issue is deleted;
    /// attachments and comments are deleted by cascade.
    private func delete(_ p: DeletePayload, in context: ModelContext) throws -> Outcome {
        let issue = try findIssue(code: p.code, workspace: p.workspace, project: p.project, in: context)
        willDeleteIssue?(issue)
        unlinkAllLabels(of: issue)
        context.delete(issue)
        try context.save()
        return .deleted
    }

    // MARK: - add_comment

    /// Same path as `IssueDetailView`'s comment `submit()` (text only): trimmed
    /// text, both sides of the relationship, and `issue.updatedAt` left alone.
    private func addComment(_ p: AddCommentPayload, in context: ModelContext) throws -> Outcome {
        let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImportError.emptyComment }

        // Idempotency: already imported (e.g. crash between save and delete).
        if let id = p.id,
           try context.fetchCount(FetchDescriptor<Comment>(predicate: #Predicate { $0.id == id })) > 0 {
            return .duplicate
        }

        let issue = try findIssue(code: p.code, workspace: p.workspace, project: p.project, in: context)
        let comment = Comment(text: text)
        if let id = p.id { comment.id = id }
        comment.issue = issue
        if issue.comments == nil { issue.comments = [] }
        issue.comments?.append(comment)
        context.insert(comment)
        do {
            try context.save()
        } catch {
            // Undo only our own changes (see `create`).
            issue.comments?.removeAll { $0.persistentModelID == comment.persistentModelID }
            context.delete(comment)
            throw error
        }
        return .imported
    }

    // MARK: - Issue and label helpers

    /// Looks up by `Issue.code` (trim, case-insensitive), optionally narrowed by the
    /// issue's workspace and project names (same matching; nil or blank = no filter).
    /// If more than one is left (two projects with the same 3-letter prefix) it is
    /// ambiguous and fails.
    private func findIssue(code: String, workspace: String? = nil, project: String? = nil,
                           in context: ModelContext) throws -> Issue {
        let wanted = Self.normalize(code)
        guard !wanted.isEmpty else { throw ImportError.emptyCode }
        let wantedWorkspace = Self.normalize(workspace ?? "")
        let wantedProject = Self.normalize(project ?? "")
        let matches = try context.fetch(FetchDescriptor<Issue>()).filter {
            Self.normalize($0.code) == wanted
                && (wantedWorkspace.isEmpty || Self.normalize($0.project?.workspace?.name ?? "") == wantedWorkspace)
                && (wantedProject.isEmpty || Self.normalize($0.project?.name ?? "") == wantedProject)
        }
        guard let first = matches.first else { throw ImportError.unknownCode(code) }
        guard matches.count == 1 else { throw ImportError.ambiguousCode(code) }
        return first
    }

    /// Labels are PER WORKSPACE (`Workspace.labels`; the UI only offers those
    /// of the project's workspace). They are matched by name (trim, case-insensitive,
    /// the oldest wins); missing ones are created like `NewLabelSheet.create()`
    /// (first color of the palette). Empty names are ignored, duplicates are collapsed.
    func resolveLabels(named names: [String], in workspace: Workspace, context: ModelContext)
        -> (all: [Orbit.Label], created: [Orbit.Label]) {
        var all: [Orbit.Label] = []
        var created: [Orbit.Label] = []
        var seen = Set<String>()
        let existing = (workspace.labels ?? []).sorted { $0.createdAt < $1.createdAt }
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.normalize(name)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            if let match = (existing + created).first(where: { Self.normalize($0.name) == key }) {
                all.append(match)
            } else {
                let label = Orbit.Label(name: name, colorHex: Color.labelPalette[0].hex)
                label.workspace = workspace
                if workspace.labels == nil { workspace.labels = [] }
                workspace.labels?.append(label)
                context.insert(label)
                created.append(label)
                all.append(label)
            }
        }
        return (all, created)
    }

    /// Both sides of the relationship, like `IssueLabelsValue.toggle`.
    func link(_ labels: [Orbit.Label], to issue: Issue) {
        for label in labels {
            if issue.labels == nil { issue.labels = [] }
            issue.labels?.append(label)
            if label.issues == nil { label.issues = [] }
            label.issues?.append(issue)
        }
    }

    /// Clears only `Issue.labels`, the side that declares the inverse; SwiftData
    /// updates `Label.issues` itself. Never remove through `Label.issues` first:
    /// if the same label is then linked again, `save()` randomly drops the link.
    func unlinkAllLabels(of issue: Issue) {
        issue.labels = []
    }

    /// Project lookup for the issue orders (see `findProject(named:workspace:in:)`).
    /// Never creates a project: those come only from `create_project` or the UI.
    /// With no workspace at all (first launch, before the seed) the order is deferred.
    private func resolveProject(named name: String, workspace: String?, in context: ModelContext) throws -> Project {
        guard !(try context.fetch(FetchDescriptor<Workspace>()).live.isEmpty) else { throw ImportError.noWorkspace }
        return try findProject(named: name, workspace: workspace, in: context)
    }

    static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// "YYYY-MM-DD" → start of that day in the local calendar.
    static func parseLocalDate(_ string: String) throws -> Date {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2])
        else { throw ImportError.invalidDueDate(string) }

        let cal = Calendar.current
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)),
              cal.dateComponents([.year, .month, .day], from: date) == DateComponents(year: y, month: m, day: d)
        else { throw ImportError.invalidDueDate(string) }
        return date
    }

    private func moveToFailed(_ file: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: failedURL, withIntermediateDirectories: true)
            var dest = failedURL.appendingPathComponent(file.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                let stamp = Int(Date().timeIntervalSince1970)
                dest = failedURL.appendingPathComponent("\(stamp)-\(file.lastPathComponent)")
            }
            try fm.moveItem(at: file, to: dest)
        } catch {
            // The file stays in the Inbox (it isn't deleted); it will be retried.
            Self.logger.error("Could not move to Failed/: \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
