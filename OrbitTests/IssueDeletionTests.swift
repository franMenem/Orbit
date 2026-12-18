import Foundation
import SwiftData
import Testing
@testable import Orbit

/// In-memory container (no CloudKit), like InboxImporterTests.
@MainActor
struct IssueDeletionTests {

    /// The container must outlive the context, so both are returned.
    private func makeContext() throws -> (container: ModelContainer, context: ModelContext) {
        let config = ModelConfiguration(
            schema: ContainerFactory.schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: ContainerFactory.schema, configurations: [config])
        return (container, container.mainContext)
    }

    private func allIssues(_ ctx: ModelContext) throws -> [Orbit.Issue] {
        try ctx.fetch(FetchDescriptor<Orbit.Issue>())
    }

    @Test func deletesIssueClosesDetailAndRemovesLabelBackReferences() throws {
        let env = try makeContext()
        let ctx = env.context
        let issue = Orbit.Issue(title: "A")
        let other = Orbit.Issue(title: "B")
        let label = Orbit.Label(name: "bug")
        ctx.insert(issue); ctx.insert(other); ctx.insert(label)
        // Wire many-to-many from both sides, like SeedData.
        for i in [issue, other] {
            i.labels = []
            i.labels?.append(label)
            if label.issues == nil { label.issues = [] }
            label.issues?.append(i)
        }
        try ctx.save()

        let selection = Selection()
        selection.selectedIssue = issue
        IssueDeletion.delete(issue, selection: selection, context: ctx)

        #expect(selection.selectedIssue == nil)
        #expect(try allIssues(ctx).map(\.title) == ["B"])
        #expect(label.issues?.map(\.title) == ["B"])
    }

    @Test func keepsSelectionWhenAnotherIssueIsSelected() throws {
        let env = try makeContext()
        let ctx = env.context
        let issue = Orbit.Issue(title: "A")
        let other = Orbit.Issue(title: "B")
        ctx.insert(issue); ctx.insert(other)
        try ctx.save()

        let selection = Selection()
        selection.selectedIssue = other
        IssueDeletion.delete(issue, selection: selection, context: ctx)

        #expect(selection.selectedIssue?.persistentModelID == other.persistentModelID)
        #expect(try allIssues(ctx).map(\.title) == ["B"])
    }

    @Test func deletingAnAlreadyDeletedIssueIsANoOp() throws {
        let env = try makeContext()
        let ctx = env.context
        let issue = Orbit.Issue(title: "A")
        ctx.insert(issue)
        try ctx.save()
        let selection = Selection()
        IssueDeletion.delete(issue, selection: selection, context: ctx)
        IssueDeletion.delete(issue, selection: selection, context: ctx)
        #expect(try allIssues(ctx).isEmpty)
    }
}
