import Foundation
import SwiftData
import Testing
@testable import Orbit

@Suite struct DueSoonTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!
        return c
    }
    private let today = DayStamp(year: 2026, month: 12, day: 18) // viernes

    private func item(_ code: String, _ day: Int, month: Int = 12, year: Int = 2026,
                      id: UUID = UUID()) -> DueSoonItem {
        DueSoonItem(issueID: id, code: code, dueDay: DayStamp(year: year, month: month, day: day))
    }

    @Test func buckets() {
        #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 17), today: today, calendar: cal) == .overdue)
        #expect(DueSoon.bucket(for: today, today: today, calendar: cal) == .today)
        #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 19), today: today, calendar: cal) == .tomorrow)
        #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 20), today: today, calendar: cal) == .nextSevenDays)
        #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 24), today: today, calendar: cal) == .nextSevenDays)
        #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 25), today: today, calendar: cal) == .later)
    }

    @Test func bucketTitles() {
        #expect(DueBucket.allCases.map(\.title) == ["Vencidos", "Hoy", "Mañana", "Próximos 7 días", "Más adelante"])
    }

    @Test func relativeTexts() {
        #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 17), today: today, calendar: cal) == "venció ayer")
        #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 15), today: today, calendar: cal) == "venció hace 3 días")
        #expect(DueSoon.relativeText(for: today, today: today, calendar: cal) == "vence hoy")
        #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 19), today: today, calendar: cal) == "vence mañana")
        #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 23), today: today, calendar: cal) == "vence el mié 23")
        #expect(DueSoon.relativeText(for: .init(year: 2027, month: 1, day: 8), today: today, calendar: cal) == "vence el 8 ene")
    }

    @Test func crossesMonthAndYear() {
        let dec30 = DayStamp(year: 2026, month: 12, day: 30)
        let jan2 = DayStamp(year: 2027, month: 1, day: 2)
        #expect(DueSoon.bucket(for: jan2, today: dec30, calendar: cal) == .nextSevenDays)
        #expect(DueSoon.relativeText(for: jan2, today: dec30, calendar: cal) == "vence el sáb 2")
    }

    @Test func sectionsSkipEmptyAndSort() {
        let items = [item("ORB-2", 20), item("ASY-1", 20), item("PY-1", 17), item("X-1", 30)]
        let sections = DueSoon.sections(items, today: today, calendar: cal)
        #expect(sections.map(\.bucket) == [.overdue, .nextSevenDays, .later])
        #expect(sections[0].items.map(\.code) == ["PY-1"])
        #expect(sections[1].items.map(\.code) == ["ASY-1", "ORB-2"])
        #expect(sections[2].items.map(\.code) == ["X-1"])
    }

    @Test func sortsByDayBeforeCode() {
        let items = [item("A-1", 22), item("Z-1", 20)]
        let sections = DueSoon.sections(items, today: today, calendar: cal)
        #expect(sections[0].items.map(\.code) == ["Z-1", "A-1"])
    }

    @Test func codesSortNumerically() {
        let sections = DueSoon.sections([item("ORB-10", 18), item("ORB-9", 18)], today: today, calendar: cal)
        #expect(sections[0].items.map(\.code) == ["ORB-9", "ORB-10"])
    }

    @Test func duplicateIssueIDsGiveOneRow() {
        let id = UUID()
        let items = [item("ORB-1", 18, id: id), item("ORB-2", 18, id: id)]
        let sections = DueSoon.sections(items, today: today, calendar: cal)
        #expect(sections.count == 1)
        #expect(sections[0].items.map(\.code) == ["ORB-1"])
        #expect(DueSoon.unique(items).map(\.code) == ["ORB-1"])
    }

    @Test func badgeCountIgnoresDuplicateIDs() {
        let id = UUID()
        let items = [item("ORB-1", 18, id: id), item("ORB-1", 18, id: id)]
        #expect(DueSoon.badgeCount(items, today: today, calendar: cal) == 1)
    }

    @Test func emptyCodeSortsLast() {
        let sections = DueSoon.sections([item("", 18), item("ORB-1", 18)], today: today, calendar: cal)
        #expect(sections[0].items.map(\.code) == ["ORB-1", ""])
    }

    @Test func badgeCountsOverdueTodayTomorrow() {
        let items = [item("A-1", 17), item("A-2", 18), item("A-3", 19), item("A-4", 20)]
        #expect(DueSoon.badgeCount(items, today: today, calendar: cal) == 3)
    }

    // MARK: - DueSoonItem.from

    @MainActor
    private func makeIssue(_ context: ModelContext, project: Project?, status: IssueStatus,
                           due: Date?, code: String = "ORB-1") throws -> Orbit.Issue {
        let issue = Orbit.Issue(title: "T")
        issue.status = status
        issue.dueDate = due
        issue.code = code
        context.insert(issue)
        if let project {
            issue.project = project
            project.issues?.append(issue)
        }
        try context.save()
        return issue
    }

    @MainActor
    private func makeProject(_ context: ModelContext, in workspace: Workspace?) throws -> Project {
        let project = Project(name: "Orbit")
        context.insert(project)
        if let workspace {
            project.workspace = workspace
            workspace.projects?.append(project)
        }
        try context.save()
        return project
    }

    @MainActor @Test func fromSkipsClosedUndatedAndDeleted() throws {
        let container = try ModelContainer(
            for: ContainerFactory.schema,
            configurations: [ModelConfiguration(schema: ContainerFactory.schema,
                                                isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let context = container.mainContext
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = try makeProject(context, in: workspace)
        let due = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 9))!

        let ok = try makeIssue(context, project: project, status: .todo, due: due, code: "ORB-7")
        let found = DueSoonItem.from(ok, calendar: cal)
        #expect(found?.issueID == ok.id)
        #expect(found?.code == "ORB-7")
        #expect(found?.dueDay == DayStamp(year: 2026, month: 12, day: 20))

        let done = try makeIssue(context, project: project, status: .done, due: due)
        #expect(DueSoonItem.from(done, calendar: cal) == nil)
        let cancelled = try makeIssue(context, project: project, status: .cancelled, due: due)
        #expect(DueSoonItem.from(cancelled, calendar: cal) == nil)
        let undated = try makeIssue(context, project: project, status: .todo, due: nil)
        #expect(DueSoonItem.from(undated, calendar: cal) == nil)

        let doomed = try makeIssue(context, project: project, status: .todo, due: due)
        context.delete(doomed)
        #expect(DueSoonItem.from(doomed, calendar: cal) == nil)

        let orphan = try makeIssue(context, project: nil, status: .todo, due: due)
        #expect(DueSoonItem.from(orphan, calendar: cal) == nil)

        let looseProject = try makeProject(context, in: nil)
        let inLoose = try makeIssue(context, project: looseProject, status: .todo, due: due)
        #expect(DueSoonItem.from(inLoose, calendar: cal) == nil)
    }

    @MainActor @Test func deletedProjectOrWorkspaceGivesNil() throws {
        let container = try ModelContainer(
            for: ContainerFactory.schema,
            configurations: [ModelConfiguration(schema: ContainerFactory.schema,
                                                isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let context = container.mainContext
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = try makeProject(context, in: workspace)
        let due = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 9))!
        let issue = try makeIssue(context, project: project, status: .todo, due: due)
        #expect(DueSoonItem.from(issue, calendar: cal) != nil)
        context.delete(workspace)
        #expect(DueSoonItem.from(issue, calendar: cal) == nil)
    }

    @MainActor @Test func lateNightDueDateKeepsItsLocalDay() throws {
        let container = try ModelContainer(
            for: ContainerFactory.schema,
            configurations: [ModelConfiguration(schema: ContainerFactory.schema,
                                                isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let context = container.mainContext
        let workspace = Workspace(name: "WS")
        context.insert(workspace)
        let project = try makeProject(context, in: workspace)
        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 30))!
        let issue = try makeIssue(context, project: project, status: .todo, due: late)
        #expect(DueSoonItem.from(issue, calendar: cal)?.dueDay == today)
    }
}
