import Foundation
import SwiftData

@Model
final class Issue {
    var id: UUID = UUID()
    var title: String = ""
    /// Short human-readable identifier, e.g. "FSL-3". Empty for issues created
    /// before this field existed until the backfill in `SeedData` runs; the UI
    /// should show "—" when empty rather than assume it's always populated.
    var code: String = ""
    var details: String = ""
    var solution: String = ""
    var status: IssueStatus = IssueStatus.backlog
    var priority: IssuePriority = IssuePriority.none
    var isPinned: Bool = false
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var dueDate: Date? = nil

    var project: Project? = nil

    // Sole declaration of the Issue↔Label inverse. Label.issues has no @Relationship macro.
    @Relationship(deleteRule: .nullify, inverse: \Label.issues)
    var labels: [Label]? = []

    @Relationship(deleteRule: .cascade, inverse: \Attachment.issue)
    var attachments: [Attachment]? = []

    @Relationship(deleteRule: .cascade, inverse: \Comment.issue)
    var comments: [Comment]? = []

    var unwrappedLabels: [Label] {
        (labels ?? []).live.sorted { $0.name < $1.name }
    }

    var unwrappedComments: [Comment] {
        (comments ?? []).live.sorted { $0.createdAt < $1.createdAt }
    }

    init(title: String = "") {
        self.title = title
    }
}

extension Issue {
    /// First 3 alphanumeric characters of the name, uppercased ("ISS" if none).
    static func codePrefix(forProjectName name: String) -> String {
        let letters = name.uppercased().filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? "ISS" : String(letters.prefix(3))
    }

    /// Generates the next sequential code for an issue about to be created in
    /// `project`, e.g. "FSL-3". Prefix = first 3 alphanumeric characters of
    /// the project name, uppercased (falls back to "ISS" if the name has
    /// none). Number = highest existing sequence number among the project's
    /// issues + 1, so it keeps counting even if the project was renamed and
    /// its prefix changed along the way.
    static func makeCode(for project: Project) -> String {
        let prefix = codePrefix(forProjectName: project.name)

        let maxN = project.unwrappedIssues
            .compactMap { $0.code.split(separator: "-").last }
            .compactMap { Int($0) }
            .max() ?? 0

        return "\(prefix)-\(maxN + 1)"
    }
}

// MARK: - Live-model guard

extension PersistentModel {
    /// False once the model was deleted (pending or saved) or detached from its
    /// context. Reading any stored property of a non-live model traps inside
    /// SwiftData, so views that hold a model (or an array of them) across a delete
    /// done outside the view update cycle (e.g. the inbox importer) must check
    /// this first. Applies to Issue, Project, Workspace, Label and SavedView.
    var isLive: Bool { !isDeleted && modelContext != nil }
}

extension Sequence where Element: PersistentModel {
    /// Drops deleted/detached models. Cheap; safe to call in a view body.
    var live: [Element] { filter(\.isLive) }
}
