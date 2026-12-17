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
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Alpha")
        context.insert(project)
        project.workspace = workspace
        _ = makeIssue("Attached", code: "ALP-1", in: project, context: context)
        let orphan = Orbit.Issue(title: "Orphan")
        orphan.code = "ORP-1"
        context.insert(orphan)
        try context.save()

        let facts = IssueFacts.collect(from: context, calendar: .current)

        #expect(facts.map(\.code) == ["ALP-1"])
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!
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
        // A ticket that was inserted and never saved.
        _ = makeIssue("Brand new", code: "ALP-2", in: project, context: context)

        let facts = IssueFacts.collect(from: context, calendar: .current)
        let byCode = Dictionary(uniqueKeysWithValues: facts.map { ($0.code, $0) })
        #expect(byCode["ALP-1"]?.status == .done)
        #expect(byCode["ALP-2"]?.title == "Brand new")
    }

    // MARK: - Coordinator

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "orbit.tests.\(UUID().uuidString)")!
    }

    /// Polls until `condition` holds or `timeout` passes.
    private func waitUntil(_ timeout: Duration = .seconds(3),
                           _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }

    private func makeTodo(in context: ModelContext, due: Date? = nil) throws -> Orbit.Issue {
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = Project(name: "Alpha")
        context.insert(project)
        project.workspace = workspace
        let issue = makeIssue("Task", code: "ALP-1", in: project, context: context)
        issue.status = .todo
        issue.dueDate = due
        try context.save()
        return issue
    }

    @Test func sharedCoordinatorHasNoCenterUnderTests() {
        #expect(NotificationCoordinator.shared.isActive == false)
    }

    @Test func startWithoutCenterRegistersNothing() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let coordinator = NotificationCoordinator(center: nil, defaults: makeDefaults())

        coordinator.start(context: context)
        _ = try makeTodo(in: context)
        try await Task.sleep(for: .milliseconds(1200))

        #expect(coordinator.isActive == false)
    }

    @Test func togglesDefaultToTrue() {
        let toggles = NotificationPrefs.toggles(makeDefaults())
        #expect(toggles == NotificationToggles(summary: true, due: true))
    }

    @Test func saveTriggersRecalculation() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let center = FakeNotificationCenter()
        let coordinator = NotificationCoordinator(center: center, defaults: makeDefaults())
        let issue = try makeTodo(in: context)

        coordinator.start(context: context)
        let appeared = await waitUntil { await center.pendingSorted().map(\.id).contains("orbit.summary") }
        #expect(appeared)

        issue.status = .done
        try context.save()
        let gone = await waitUntil(.milliseconds(3000)) {
            await center.pendingSorted().map(\.id).contains("orbit.summary") == false
        }
        #expect(gone)
    }

    @Test func settingsChangedRecalculates() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let center = FakeNotificationCenter()
        let defaults = makeDefaults()
        let coordinator = NotificationCoordinator(center: center, defaults: defaults, debounce: .seconds(600))
        _ = try makeTodo(in: context)
        coordinator.start(context: context)
        let appeared = await waitUntil { await center.pendingSorted().map(\.id).contains("orbit.summary") }
        #expect(appeared)

        defaults.set(false, forKey: NotificationPrefs.summaryKey)
        coordinator.settingsChanged()

        let gone = await waitUntil {
            await center.pendingSorted().map(\.id).contains("orbit.summary") == false
        }
        #expect(gone)
    }

    @Test func undeterminedPermissionIsRequestedOnceAndNotAwaited() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let center = FakeNotificationCenter()
        await center.setAuth(.notDetermined)
        await center.setHangAuthorizationRequest(true)
        let coordinator = NotificationCoordinator(center: center, defaults: makeDefaults(), debounce: .seconds(600))
        _ = try makeTodo(in: context)

        coordinator.start(context: context)
        let requested = await waitUntil { await center.authorizationRequests == 1 }
        #expect(requested)

        coordinator.settingsChanged()   // a second recalculation
        let clock = ContinuousClock()
        // A timeout far above the bound: only a truly independent request passes.
        let elapsed = await clock.measure { await coordinator.finalRecalculation(timeout: .seconds(10)) }
        try await Task.sleep(for: .milliseconds(300))

        #expect(elapsed < .seconds(1))
        #expect(await center.authorizationRequests == 1)
        #expect(await center.addedIDs.isEmpty)   // not authorized yet: nothing is scheduled
    }

    @Test func finalRecalculationSavesFirst() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let center = FakeNotificationCenter()
        let coordinator = NotificationCoordinator(center: center, defaults: makeDefaults(), debounce: .seconds(600))
        let due = Calendar.current.date(byAdding: .day, value: 5, to: .now)
        let issue = try makeTodo(in: context, due: due)
        coordinator.start(context: context)
        let ticketID = issue.id.uuidString
        let hasDueNotices = { await center.pendingSorted().contains { $0.id.contains(ticketID) } }
        let appeared = await waitUntil { await hasDueNotices() }
        #expect(appeared)

        issue.status = .done   // not saved
        await coordinator.finalRecalculation()

        #expect(context.hasChanges == false)
        #expect(await hasDueNotices() == false)
    }

    @Test func finalRecalculationRespectsTimeout() async throws {
        let (container, context) = try makeStore()
        defer { withExtendedLifetime(container) {} }
        let center = FakeNotificationCenter()
        await center.setAddDelay(.seconds(5))
        let coordinator = NotificationCoordinator(center: center, defaults: makeDefaults(), debounce: .seconds(600))
        _ = try makeTodo(in: context)
        coordinator.start(context: context)

        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await coordinator.finalRecalculation(timeout: .milliseconds(200))
        }

        #expect(elapsed < .seconds(1))
    }
}
