import Foundation

// Pure keyboard-navigation logic for the issue list. `nonisolated` on purpose,
// like `DayStamp`: no UI or model state, so tests can call it from anywhere.

nonisolated enum ListStep { case previous, next }

nonisolated enum IssueListNavigation {
    /// The id one step away from `current` in `order`, clamped at both ends.
    /// If `current` is nil or not in `order` (e.g. its group is collapsed),
    /// `.next` gives the first id and `.previous` the last. Empty order gives nil.
    static func neighbor(of current: UUID?, in order: [UUID], step: ListStep) -> UUID? {
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else {
            return step == .next ? order.first : order.last
        }
        switch step {
        case .next: return order[min(index + 1, order.count - 1)]
        case .previous: return order[max(index - 1, 0)]
        }
    }

    /// Ids of the groups that are not collapsed, in the order given.
    static func visibleOrder(groups: [(status: IssueStatus, ids: [UUID])], collapsed: Set<IssueStatus>) -> [UUID] {
        groups.filter { !collapsed.contains($0.status) }.flatMap(\.ids)
    }
}
