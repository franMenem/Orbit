import Foundation
import SwiftData

extension IssueFacts {
    /// Only issues the interface can show: workspace → project → issue, all live.
    /// Fetching goes through the context, so unsaved changes are included.
    @MainActor
    static func collect(from context: ModelContext, calendar: Calendar) -> [IssueFacts] {
        let workspaces = (try? context.fetch(FetchDescriptor<Workspace>())) ?? []
        return workspaces.live.flatMap { workspace in
            workspace.unwrappedProjects.flatMap { project in
                project.unwrappedIssues.map { issue in
                    IssueFacts(
                        id: issue.id,
                        code: issue.code,
                        title: issue.title,
                        status: issue.status,
                        dueDay: issue.dueDate.map { DayStamp($0, calendar: calendar) }
                    )
                }
            }
        }
    }
}
