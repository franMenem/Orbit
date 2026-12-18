import Testing
@testable import Orbit

@Suite struct IssueStatusTests {
    @Test(arguments: IssueStatus.allCases)
    func isClosedOnlyForDoneAndCancelled(status: IssueStatus) {
        #expect(status.isClosed == (status == .done || status == .cancelled))
    }
}
