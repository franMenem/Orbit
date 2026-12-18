import Foundation
import SwiftData
import Testing
@testable import Orbit

@MainActor @Suite struct SelectionInboxTests {
    private struct Env {
        let container: ModelContainer
        let selection = Selection()
        let project: Project
        let issue: Orbit.Issue
        let savedView: SavedView
    }

    private func makeEnv() throws -> Env {
        let config = ModelConfiguration(schema: ContainerFactory.schema,
                                        isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        let ctx = container.mainContext
        let ws = Workspace(name: "WS")
        ctx.insert(ws)
        let project = Project(name: "P")
        project.workspace = ws
        ctx.insert(project)
        let issue = Orbit.Issue(title: "T")
        issue.project = project
        ctx.insert(issue)
        let view = SavedView(name: "V")
        view.workspace = ws
        ctx.insert(view)
        try ctx.save()
        return Env(container: container, project: project, issue: issue, savedView: view)
    }

    @Test func choosingSavedViewFromProjectKeepsSavedView() throws {
        let e = try makeEnv()
        e.selection.selectedProject = e.project
        e.selection.selectedSavedView = e.savedView
        #expect(e.selection.selectedSavedView == e.savedView)
        #expect(e.selection.selectedProject == nil)
    }

    @Test func openingInboxClearsOtherModes() throws {
        let e = try makeEnv()
        e.selection.selectedProject = e.project
        e.selection.selectedIssue = e.issue
        e.selection.showsInbox = true
        #expect(e.selection.selectedProject == nil)
        #expect(e.selection.selectedSavedView == nil)
        #expect(e.selection.selectedIssue == nil)
        #expect(e.selection.showsInbox)
    }

    @Test func openingInboxClearsSavedView() throws {
        let e = try makeEnv()
        e.selection.selectedSavedView = e.savedView
        e.selection.showsInbox = true
        #expect(e.selection.selectedSavedView == nil)
    }

    @Test func choosingProjectClosesInbox() throws {
        let e = try makeEnv()
        e.selection.showsInbox = true
        e.selection.selectedProject = e.project
        #expect(!e.selection.showsInbox)
    }

    @Test func choosingSavedViewClosesInbox() throws {
        let e = try makeEnv()
        e.selection.showsInbox = true
        e.selection.selectedSavedView = e.savedView
        #expect(!e.selection.showsInbox)
        #expect(e.selection.selectedSavedView == e.savedView)
    }

    @Test func pickingIssueKeepsInbox() throws {
        let e = try makeEnv()
        e.selection.showsInbox = true
        e.selection.selectedIssue = e.issue
        #expect(e.selection.showsInbox)
        #expect(e.selection.selectedIssue == e.issue)
    }

    @Test func revealLeavesInbox() throws {
        let e = try makeEnv()
        e.selection.showsInbox = true
        e.selection.reveal(e.issue)
        #expect(!e.selection.showsInbox)
        #expect(e.selection.selectedProject == e.project)
        #expect(e.selection.selectedIssue == e.issue)
    }

    @Test func revealWithoutProjectKeepsInbox() throws {
        let e = try makeEnv()
        let orphan = Orbit.Issue(title: "orphan")
        e.container.mainContext.insert(orphan)
        e.selection.showsInbox = true
        e.selection.reveal(orphan)
        #expect(e.selection.showsInbox)
        #expect(e.selection.selectedIssue == orphan)
    }
}
