import SwiftUI
import SwiftData

/// Shared "delete a ticket" behaviour for the issue list and the Inbox: the delete
/// routine, the confirmation dialog and the Pin/Delete context menu.
enum IssueDeletion {
    /// Deletes `issue`. Clears the selection only if it is the deleted ticket (which closes
    /// the detail), removes label back-references (their delete rule is `.nullify`), then saves.
    /// No-op when the model is already gone (an importer delete can land first).
    @MainActor
    static func delete(_ issue: Issue, selection: Selection, context: ModelContext) {
        guard issue.isLive else { return }
        let id = issue.persistentModelID
        if selection.selectedIssue?.persistentModelID == id {
            selection.selectedIssue = nil
        }
        // Relationship cleanup: SwiftData cascade rules handle project.issues,
        // but we manually clear label references since deleteRule is .nullify.
        for label in (issue.labels ?? []).live {
            label.issues?.removeAll { $0.persistentModelID == id }
        }
        context.delete(issue)
        try? context.save()
    }
}

private struct IssueDeleteDialog: ViewModifier {
    /// The ticket the dialog was opened for. The dialog deletes this one, not
    /// `selection.selectedIssue`, which can change while it is up
    /// (e.g. a notification tap reveals another ticket).
    @Binding var pending: Issue?
    @Environment(Selection.self) private var selection
    @Environment(\.modelContext) private var context

    private var title: String {
        let title = pending.flatMap { $0.isLive ? $0.title : nil } ?? ""
        return "Delete \"\(title.isEmpty ? "Untitled" : title)\"?"
    }

    func body(content: Content) -> some View {
        // The issue comes from `presenting:` because dismissing clears `pending`, possibly before the button action runs.
        content.confirmationDialog(
            title,
            isPresented: Binding(get: { pending?.isLive == true }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { issue in
            Button("Delete", role: .destructive) {
                pending = nil
                IssueDeletion.delete(issue, selection: selection, context: context)
            }
        } message: { _ in
            Text("This action cannot be undone.")
        }
    }
}

private struct IssueRowMenu: ViewModifier {
    let issue: Issue
    @Binding var pending: Issue?
    @Environment(Selection.self) private var selection
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                issue.isPinned.toggle()
                try? context.save()
            } label: {
                SwiftUI.Label(
                    issue.isPinned ? "Unpin" : "Pin to top",
                    systemImage: issue.isPinned ? "pin.slash" : "pin"
                )
            }
            Divider()
            Button("Delete", role: .destructive) {
                selection.selectedIssue = issue
                pending = issue
            }
        }
    }
}

extension View {
    /// Confirmation dialog ("Delete "<title>"?") that deletes `pending` on confirm.
    /// Set `pending` to ask; it is cleared on confirm or cancel.
    func issueDeleteDialog(pending: Binding<Issue?>) -> some View {
        modifier(IssueDeleteDialog(pending: pending))
    }

    /// Pin/Unpin and Delete context menu for an issue row; Delete sets `pending`.
    func issueRowMenu(for issue: Issue, pending: Binding<Issue?>) -> some View {
        modifier(IssueRowMenu(issue: issue, pending: pending))
    }
}
