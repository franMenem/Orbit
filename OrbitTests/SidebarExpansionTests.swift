import Testing
import Foundation
@testable import Orbit

@Suite struct SidebarExpansionTests {
    let a = UUID(), b = UUID()

    @Test func everythingStartsCollapsed() {
        #expect(!SidebarExpansion().isExpanded(UUID()))
    }

    @Test func expandingOneLeavesTheOthersCollapsed() {
        var expansion = SidebarExpansion()
        expansion.setExpanded(true, for: a)
        #expect(expansion.isExpanded(a))
        #expect(!expansion.isExpanded(b))
    }

    @Test func collapsingClosesIt() {
        var expansion = SidebarExpansion()
        expansion.setExpanded(true, for: a)
        expansion.setExpanded(false, for: a)
        #expect(!expansion.isExpanded(a))
    }

    @Test func expandIsIdempotent() {
        var expansion = SidebarExpansion()
        expansion.expand(a)
        expansion.expand(a)
        #expect(expansion.isExpanded(a))
        #expect(expansion.expandedWorkspaceIDs.count == 1)
    }

    @Test func collapsingSomethingCollapsedIsANoOp() {
        var expansion = SidebarExpansion()
        expansion.setExpanded(false, for: a)
        #expect(expansion == SidebarExpansion())
    }
}
