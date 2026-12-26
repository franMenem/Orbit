import Foundation

/// Which workspaces are expanded in the sidebar. Starts empty: every
/// workspace is collapsed until the user opens it. Not persisted.
nonisolated struct SidebarExpansion: Equatable {
    private(set) var expandedWorkspaceIDs: Set<UUID> = []

    func isExpanded(_ workspaceID: UUID) -> Bool {
        expandedWorkspaceIDs.contains(workspaceID)
    }

    mutating func setExpanded(_ expanded: Bool, for workspaceID: UUID) {
        if expanded {
            expandedWorkspaceIDs.insert(workspaceID)
        } else {
            expandedWorkspaceIDs.remove(workspaceID)
        }
    }

    /// Opens the workspace (no-op if already open). Used when a project is created in it.
    mutating func expand(_ workspaceID: UUID) {
        setExpanded(true, for: workspaceID)
    }
}
