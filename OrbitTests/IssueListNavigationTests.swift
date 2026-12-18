import Testing
import Foundation
@testable import Orbit

@Suite struct IssueListNavigationTests {
    let a = UUID(), b = UUID(), c = UUID()
    var order: [UUID] { [a, b, c] }

    @Test func nextFromNothingIsFirst() { #expect(IssueListNavigation.neighbor(of: nil, in: order, step: .next) == a) }
    @Test func previousFromNothingIsLast() { #expect(IssueListNavigation.neighbor(of: nil, in: order, step: .previous) == c) }
    @Test func nextMovesDown() { #expect(IssueListNavigation.neighbor(of: a, in: order, step: .next) == b) }
    @Test func previousMovesUp() { #expect(IssueListNavigation.neighbor(of: b, in: order, step: .previous) == a) }
    @Test func stopsAtTheEnds() {
        #expect(IssueListNavigation.neighbor(of: c, in: order, step: .next) == c)
        #expect(IssueListNavigation.neighbor(of: a, in: order, step: .previous) == a)
    }
    @Test func currentNotVisibleStartsOver() {
        #expect(IssueListNavigation.neighbor(of: UUID(), in: order, step: .next) == a)
        #expect(IssueListNavigation.neighbor(of: UUID(), in: order, step: .previous) == c)
    }
    @Test func collapsedGroupsAreSkipped() {
        let groups: [(status: IssueStatus, ids: [UUID])] = [(.todo, [a]), (.inProgress, [b]), (.done, [c])]
        #expect(IssueListNavigation.visibleOrder(groups: groups, collapsed: [.inProgress]) == [a, c])
    }
    @Test func emptyOrderGivesNil() { #expect(IssueListNavigation.neighbor(of: a, in: [], step: .next) == nil) }
}
