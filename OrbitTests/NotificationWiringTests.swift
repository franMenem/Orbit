import Foundation
import SwiftData
import Testing
@testable import Orbit

@MainActor
struct NotificationWiringTests {

    /// The container must outlive the context, so both are returned.
    private func makeStore() throws -> (container: ModelContainer, context: ModelContext) {
        let config = ModelConfiguration(
            schema: ContainerFactory.schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        return (container, container.mainContext)
    }

    private func makeIssue(_ title: String, code: String, in project: Project,
                           context: ModelContext) -> Orbit.Issue {
        let issue = Orbit.Issue(title: title)
        issue.code = code
        context.insert(issue)
        issue.project = project
        return issue
    }

    @Test func collectWalksWorkspaceProjectIssue() throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Alpha")
        context.insert(project)
        project.workspace = workspace
        let first = makeIssue("First", code: "ALP-1", in: project, context: context)
        first.status = .inProgress
        _ = makeIssue("Second", code: "ALP-2", in: project, context: context)
        try context.save()

        let facts = IssueFacts.collect(from: context, calendar: .current)

        #expect(facts.count == 2)
        let byCode = Dictionary(uniqueKeysWithValues: facts.map { ($0.code, $0) })
        #expect(byCode["ALP-1"]?.title == "First")
        #expect(byCode["ALP-1"]?.status == .inProgress)
        #expect(byCode["ALP-2"]?.title == "Second")
        #expect(byCode["ALP-2"]?.status == .backlog)
    }

    @Test func collectSkipsIssuesWithoutProject() throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let orphan = Orbit.Issue(title: "Orphan")
        context.insert(orphan)
        try context.save()

        #expect(IssueFacts.collect(from: context, calendar: .current).isEmpty)
    }

    @Test func collectUsesLocalDayOfDueDate() throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Alpha")
        context.insert(project)
        project.workspace = workspace
        let issue = makeIssue("Late", code: "ALP-1", in: project, context: context)
        let calendar = Calendar.current
        issue.dueDate = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 19, hour: 23, minute: 30
        ))
        try context.save()

        let facts = IssueFacts.collect(from: context, calendar: calendar)

        #expect(facts.first?.dueDay == DayStamp(year: 2026, month: 12, day: 19))
    }

    @Test func collectSeesUnsavedChanges() throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Alpha")
        context.insert(project)
        project.workspace = workspace
        let issue = makeIssue("Edit me", code: "ALP-1", in: project, context: context)
        try context.save()

        issue.status = .done

        let facts = IssueFacts.collect(from: context, calendar: .current)
        #expect(facts.first?.status == .done)
    }
}
