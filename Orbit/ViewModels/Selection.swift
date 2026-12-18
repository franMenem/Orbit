import Foundation
import Observation
import SwiftData

/// Shared selection state owned by RootSplitView and injected via .environment.
/// Children read it with @Environment(Selection.self) — never instantiate their own copy.
@Observable
final class Selection {
    var selectedProject: Project? {
        didSet {
            if selectedProject != nil { showsInbox = false }
            if selectedProject?.persistentModelID != oldValue?.persistentModelID {
                selectedIssue = nil
                // Only a real project replaces a saved view. Clearing the project
                // (which choosing a saved view does) must not clear the view again.
                if selectedProject != nil { selectedSavedView = nil }
            }
        }
    }
    var selectedIssue: Issue?
    /// When set, content pane shows workspace-wide issues filtered by this view's config.
    /// Setting this clears selectedProject so the two modes are mutually exclusive.
    var selectedSavedView: SavedView? {
        didSet {
            if selectedSavedView != nil { showsInbox = false }
            if selectedSavedView?.persistentModelID != oldValue?.persistentModelID {
                if selectedSavedView != nil { selectedProject = nil }
                selectedIssue = nil
            }
        }
    }
    /// The due-date Inbox is open in the content column. Mutually exclusive with a
    /// project and a saved view; picking a ticket inside it leaves it open.
    var showsInbox = false {
        didSet {
            if showsInbox && !oldValue {
                selectedProject = nil
                selectedSavedView = nil
                selectedIssue = nil
            }
        }
    }

    // MARK: - Opening a ticket from outside the list (notification tap)

    /// Project first, then the ticket. Leaves a saved view if one was open.
    /// An issue without a project keeps the current project and selects only the issue.
    func reveal(_ issue: Issue) {
        selectedSavedView = nil
        if let project = issue.project {
            showsInbox = false
            selectedProject = project   // clears selectedIssue only if the project changes
        }
        selectedIssue = issue
    }

    // MARK: - Deletions done outside the UI (inbox importer)

    /// Call BEFORE `project` is deleted: drops every reference that would
    /// otherwise point at a dead model.
    func projectWillBeDeleted(_ project: Project) {
        let id = project.persistentModelID
        if selectedProject?.persistentModelID == id {
            selectedProject = nil   // also clears selectedIssue / selectedSavedView
        }
        if selectedIssue?.project?.persistentModelID == id {
            selectedIssue = nil
        }
    }

    /// Call BEFORE `workspace` is deleted (cascade: its projects, issues, saved views).
    func workspaceWillBeDeleted(_ workspace: Workspace) {
        let id = workspace.persistentModelID
        if selectedProject?.workspace?.persistentModelID == id {
            selectedProject = nil
        }
        if selectedSavedView?.workspace?.persistentModelID == id {
            selectedSavedView = nil
        }
        if selectedIssue?.project?.workspace?.persistentModelID == id {
            selectedIssue = nil
        }
    }

    /// Drops any selection that points at a model that is no longer live
    /// (safety net; the `willDelete…` hooks are the primary mechanism).
    func dropDeadReferences() {
        if let p = selectedProject, !p.isLive { selectedProject = nil }
        if let v = selectedSavedView, !v.isLive { selectedSavedView = nil }
        if let i = selectedIssue, !i.isLive { selectedIssue = nil }
    }
}
