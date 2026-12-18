import Foundation
import SwiftData

@Model
final class Project {
    var id: UUID = UUID()
    var name: String = "New Project"
    var details: String = ""
    var createdAt: Date = Date.now

    var workspace: Workspace? = nil

    @Relationship(deleteRule: .cascade, inverse: \Issue.project)
    var issues: [Issue]? = []

    var unwrappedIssues: [Issue] {
        (issues ?? []).live
    }

    /// True when the project has at least one live issue and every one is
    /// Done or Cancelled.
    var isComplete: Bool {
        let issues = unwrappedIssues
        return !issues.isEmpty && issues.allSatisfy { $0.status == .done || $0.status == .cancelled }
    }

    init(name: String = "New Project") {
        self.name = name
    }
}
