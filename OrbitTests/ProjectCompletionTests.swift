import Foundation
import SwiftData
import Testing
@testable import Orbit

@MainActor
@Suite struct ProjectCompletionTests {

    private func makeProject(statuses: [IssueStatus]) throws -> (container: ModelContainer, project: Project, issues: [Orbit.Issue]) {
        let config = ModelConfiguration(
            schema: ContainerFactory.schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        let context = container.mainContext
        let project = Project(name: "P")
        context.insert(project)
        var issues: [Orbit.Issue] = []
        for status in statuses {
            let issue = Orbit.Issue(title: "T")
            issue.status = status
            context.insert(issue)
            issue.project = project
            project.issues?.append(issue)
            issues.append(issue)
        }
        try context.save()
        return (container, project, issues)
    }

    @Test func emptyProjectIsNotComplete() throws {
        let env = try makeProject(statuses: [])
        #expect(!env.project.isComplete)
    }

    @Test func doneAndCancelledIsComplete() throws {
        let env = try makeProject(statuses: [.done, .cancelled, .done])
        #expect(env.project.isComplete)
    }

    @Test func anyOpenStatusIsNotComplete() throws {
        for open in [IssueStatus.backlog, .todo, .inProgress] {
            let env = try makeProject(statuses: [.done, open])
            #expect(!env.project.isComplete)
        }
    }

    @Test func deletingEveryIssueIsNotComplete() throws {
        let env = try makeProject(statuses: [.done])
        env.container.mainContext.delete(env.issues[0])
        #expect(!env.project.isComplete)
    }
}
