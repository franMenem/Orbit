import Foundation
import SwiftData

/// Orders that manage the structure: workspaces and projects
/// (`create_workspace`, `update_workspace`, `delete_workspace`, `create_project`,
/// `update_project`, `delete_project`). Same per-file contract as the issue orders
/// (see `InboxImporter`): validate everything BEFORE mutating, save, and undo only
/// our own changes if the save fails. The order's `"id"` is the order UUID written
/// by the API: for creates it becomes the new model's id (idempotency).
///
/// Names are compared trimmed + case-insensitive. Workspace names are unique among
/// workspaces; project names are unique WITHIN a workspace (the same name may exist in
/// several workspaces). Orders that reference a project take an optional `"workspace"`
/// key to say which one; without it the name must match exactly one project overall.
/// If the existing data already has duplicates, a lookup by that name fails as ambiguous.
extension InboxImporter {

    // MARK: - Payloads

    struct CreateWorkspacePayload: Decodable {
        let id: UUID?
        let name: String
        let details: String
        let accentHex: String

        enum CodingKeys: String, CodingKey {
            case id, name, details
            case accentHex = "accent_hex"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            details = try c.decodeIfPresent(String.self, forKey: .details) ?? ""
            accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? ""
        }
    }

    struct UpdateWorkspacePayload: Decodable {
        let workspace: String
        let name: String?
        let details: String?
        let accentHex: String?

        enum CodingKeys: String, CodingKey {
            case workspace, name, details
            case accentHex = "accent_hex"
        }
    }

    struct DeleteWorkspacePayload: Decodable {
        let workspace: String
        let force: Bool?
    }

    struct CreateProjectPayload: Decodable {
        let id: UUID?
        let name: String
        let workspace: String
        let details: String

        enum CodingKeys: String, CodingKey { case id, name, workspace, details }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            workspace = try c.decode(String.self, forKey: .workspace)
            details = try c.decodeIfPresent(String.self, forKey: .details) ?? ""
        }
    }

    struct UpdateProjectPayload: Decodable {
        let project: String
        let workspace: String?
        let name: String?
        let details: String?
        let moveToWorkspace: String?

        enum CodingKeys: String, CodingKey {
            case project, workspace, name, details
            case moveToWorkspace = "move_to_workspace"
        }
    }

    struct DeleteProjectPayload: Decodable {
        let project: String
        let workspace: String?
    }

    // MARK: - Lookups

    private static func trimmed(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func allWorkspaces(_ context: ModelContext) throws -> [Workspace] {
        try context.fetch(FetchDescriptor<Workspace>(sortBy: [SortDescriptor(\.createdAt)])).live
    }

    private func allProjects(_ context: ModelContext) throws -> [Project] {
        try context.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.createdAt)])).live
    }

    private func findWorkspace(named name: String, in context: ModelContext) throws -> Workspace {
        let wanted = Self.normalize(name)
        guard !wanted.isEmpty else { throw ImportError.emptyWorkspaceName }
        let matches = try allWorkspaces(context).filter { Self.normalize($0.name) == wanted }
        guard let first = matches.first else { throw ImportError.unknownWorkspace(Self.trimmed(name)) }
        guard matches.count == 1 else { throw ImportError.ambiguousWorkspace(Self.trimmed(name)) }
        return first
    }

    /// Finds the project `name`. With `workspace`, looks only in that workspace;
    /// without it, the name must match exactly one project across all workspaces.
    func findProject(named name: String, workspace workspaceName: String?, in context: ModelContext) throws -> Project {
        let wanted = Self.normalize(name)
        guard !wanted.isEmpty else { throw ImportError.emptyProjectName }
        let workspace = try workspaceName.map { try findWorkspace(named: $0, in: context) }
        let matches = try allProjects(context).filter {
            Self.normalize($0.name) == wanted
                && (workspace == nil || $0.workspace?.persistentModelID == workspace?.persistentModelID)
        }
        guard let first = matches.first else {
            throw ImportError.unknownProject(Self.trimmed(name), workspace: workspace?.name)
        }
        guard matches.count == 1 else {
            let names = Array(Set(matches.map { $0.workspace?.name ?? "(none)" })).sorted()
            throw ImportError.ambiguousProject(Self.trimmed(name), workspaces: names)
        }
        return first
    }

    /// Throws if another workspace (not `excluding`) already uses this name.
    private func ensureWorkspaceNameFree(_ name: String, excluding: Workspace? = nil, in context: ModelContext) throws {
        let key = Self.normalize(name)
        let taken = try allWorkspaces(context).contains {
            Self.normalize($0.name) == key && $0.persistentModelID != excluding?.persistentModelID
        }
        if taken { throw ImportError.duplicateWorkspaceName(name) }
    }

    /// Throws if another project (not `excluding`) in `workspace` already uses this name.
    private func ensureProjectNameFree(_ name: String, in workspace: Workspace, excluding: Project? = nil) throws {
        let key = Self.normalize(name)
        let taken = workspace.unwrappedProjects.contains {
            Self.normalize($0.name) == key && $0.persistentModelID != excluding?.persistentModelID
        }
        if taken { throw ImportError.duplicateProjectName(name, workspace: workspace.name) }
    }

    /// "" (default accent) or "#RRGGBB" / "RRGGBB" → normalized "#RRGGBB" (uppercase).
    private func normalizedAccentHex(_ raw: String) throws -> String {
        let t = Self.trimmed(raw)
        if t.isEmpty { return "" }
        let digits = t.hasPrefix("#") ? String(t.dropFirst()) : t
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { throw ImportError.invalidAccentHex(raw) }
        return "#" + digits.uppercased()
    }

    // MARK: - create_workspace

    func createWorkspace(_ p: CreateWorkspacePayload, in context: ModelContext) throws -> Outcome {
        let name = Self.trimmed(p.name)
        guard !name.isEmpty else { throw ImportError.emptyWorkspaceName }
        let accent = try normalizedAccentHex(p.accentHex)

        // Idempotency: already imported (e.g. crash between save and delete).
        if let id = p.id,
           try context.fetchCount(FetchDescriptor<Workspace>(predicate: #Predicate { $0.id == id })) > 0 {
            return .duplicate
        }
        try ensureWorkspaceNameFree(name, in: context)

        // Same as SidebarView.addWorkspace(), with the given fields.
        let workspace = Workspace(name: name)
        if let id = p.id { workspace.id = id }
        workspace.details = p.details.trimmingCharacters(in: .whitespaces)
        workspace.accentHex = accent
        context.insert(workspace)
        do {
            try context.save()
        } catch {
            context.delete(workspace)
            throw error
        }
        return .imported
    }

    // MARK: - update_workspace

    func updateWorkspace(_ p: UpdateWorkspacePayload, in context: ModelContext) throws -> Outcome {
        let workspace = try findWorkspace(named: p.workspace, in: context)

        // Validate everything BEFORE mutating anything.
        guard p.name != nil || p.details != nil || p.accentHex != nil else { throw ImportError.noChanges }
        let name = try p.name.map { raw -> String in
            let t = Self.trimmed(raw)
            guard !t.isEmpty else { throw ImportError.emptyWorkspaceName }
            try ensureWorkspaceNameFree(t, excluding: workspace, in: context)
            return t
        }
        let accent = try p.accentHex.map(normalizedAccentHex)

        let old = (name: workspace.name, details: workspace.details, accentHex: workspace.accentHex)
        if let name { workspace.name = name }
        if let d = p.details { workspace.details = d.trimmingCharacters(in: .whitespaces) }
        if let accent { workspace.accentHex = accent }
        do {
            try context.save()
        } catch {
            workspace.name = old.name; workspace.details = old.details; workspace.accentHex = old.accentHex
            throw error
        }
        return .updated
    }

    // MARK: - delete_workspace

    func deleteWorkspace(_ p: DeleteWorkspacePayload, in context: ModelContext) throws -> Outcome {
        let workspace = try findWorkspace(named: p.workspace, in: context)
        guard try allWorkspaces(context).count > 1 else { throw ImportError.lastWorkspace }
        let projects = workspace.unwrappedProjects
        if !projects.isEmpty, p.force != true {
            throw ImportError.workspaceNotEmpty(name: workspace.name, projects: projects.count)
        }

        // Same path as the sidebar's "Delete Workspace" (cascade: projects → issues,
        // labels, saved views), after releasing the label links like `delete` does.
        willDeleteWorkspace?(workspace)
        for issue in projects.flatMap(\.unwrappedIssues) { unlinkAllLabels(of: issue) }
        context.delete(workspace)
        try context.save()
        return .deleted
    }

    // MARK: - create_project

    func createProject(_ p: CreateProjectPayload, in context: ModelContext) throws -> Outcome {
        let name = Self.trimmed(p.name)
        guard !name.isEmpty else { throw ImportError.emptyProjectName }
        let workspace = try findWorkspace(named: p.workspace, in: context)

        // Idempotency (see createWorkspace).
        if let id = p.id,
           try context.fetchCount(FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })) > 0 {
            return .duplicate
        }
        try ensureProjectNameFree(name, in: workspace)

        // Same as SidebarView.addProject(to:), with the given fields.
        let project = Project(name: name)
        if let id = p.id { project.id = id }
        project.details = p.details.trimmingCharacters(in: .whitespaces)
        project.workspace = workspace
        if workspace.projects == nil { workspace.projects = [] }
        workspace.projects?.append(project)
        context.insert(project)
        do {
            try context.save()
        } catch {
            workspace.projects?.removeAll { $0.persistentModelID == project.persistentModelID }
            context.delete(project)
            throw error
        }
        return .imported
    }

    // MARK: - update_project

    func updateProject(_ p: UpdateProjectPayload, in context: ModelContext) throws -> Outcome {
        let project = try findProject(named: p.project, workspace: p.workspace, in: context)

        // Validate everything BEFORE mutating anything.
        guard p.name != nil || p.details != nil || p.moveToWorkspace != nil else { throw ImportError.noChanges }
        let name = try p.name.map { raw -> String in
            let t = Self.trimmed(raw)
            guard !t.isEmpty else { throw ImportError.emptyProjectName }
            return t
        }
        let destination = try p.moveToWorkspace.map { try findWorkspace(named: $0, in: context) }
        let oldWorkspace = project.workspace
        // The final name must be free in the workspace the project ends up in.
        if let finalWorkspace = destination ?? oldWorkspace, name != nil || destination != nil {
            try ensureProjectNameFree(name ?? project.name, in: finalWorkspace, excluding: project)
        }
        let isMove = destination.map { $0.persistentModelID != oldWorkspace?.persistentModelID } ?? false

        // Previous state, to undo only our own changes if the save fails.
        let old = (name: project.name, details: project.details)
        let oldLabels = project.unwrappedIssues.map { ($0, $0.unwrappedLabels) }
        var createdLabels: [Orbit.Label] = []

        if let name { project.name = name }
        if let d = p.details { project.details = d.trimmingCharacters(in: .whitespaces) }

        if isMove, let destination {
            project.workspace = destination
            if destination.projects == nil { destination.projects = [] }
            destination.projects?.append(project)
            oldWorkspace?.projects?.removeAll { $0.persistentModelID == project.persistentModelID }
            // Labels are per workspace: re-resolve each issue's labels by name in the
            // destination (missing ones are created there), like the issue-move path.
            for (issue, labels) in oldLabels {
                let (resolved, created) = resolveLabels(named: labels.map(\.name), in: destination, context: context)
                createdLabels += created
                unlinkAllLabels(of: issue)
                link(resolved, to: issue)
            }
        }

        do {
            try context.save()
        } catch {
            project.name = old.name; project.details = old.details
            if isMove, let destination {
                destination.projects?.removeAll { $0.persistentModelID == project.persistentModelID }
                project.workspace = oldWorkspace
                if let oldWorkspace,
                   !(oldWorkspace.projects ?? []).contains(where: { $0.persistentModelID == project.persistentModelID }) {
                    oldWorkspace.projects?.append(project)
                }
                for (issue, labels) in oldLabels {
                    unlinkAllLabels(of: issue)
                    link(labels, to: issue)
                }
                for label in createdLabels {
                    destination.labels?.removeAll { $0.persistentModelID == label.persistentModelID }
                    context.delete(label)
                }
            }
            throw error
        }
        if isMove { didMoveProject?(project) }
        return .updated
    }

    // MARK: - delete_project

    /// Same path as `SidebarView.deleteProject`: always cascades to the project's issues
    /// (and their attachments and comments), after releasing the label links.
    func deleteProject(_ p: DeleteProjectPayload, in context: ModelContext) throws -> Outcome {
        let project = try findProject(named: p.project, workspace: p.workspace, in: context)
        willDeleteProject?(project)
        for issue in project.unwrappedIssues { unlinkAllLabels(of: issue) }
        context.delete(project)
        try context.save()
        return .deleted
    }
}
