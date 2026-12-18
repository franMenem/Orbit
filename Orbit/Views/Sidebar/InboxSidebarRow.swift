import SwiftUI
import SwiftData

/// "Inbox" entry above the workspaces: opens the due-date Inbox and shows how many
/// tickets are overdue, due today or due tomorrow (hidden when zero).
struct InboxSidebarRow: View {
    @Query private var allIssues: [Issue]
    @Environment(Selection.self) private var selection
    @State private var isHovered = false

    private let calendar = Calendar.autoupdatingCurrent
    @State private var today = DayStamp(Date(), calendar: Calendar.autoupdatingCurrent)

    private var isSelected: Bool { selection.showsInbox }

    private var badge: Int {
        let items = allIssues.live.compactMap { DueSoonItem.from($0, calendar: calendar) }
        return DueSoon.badgeCount(items, today: today, calendar: calendar)
    }

    var body: some View {
        let badge = self.badge
        HStack(spacing: 6) {
            Image(systemName: "tray")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Nocturne.accent : Nocturne.Neutral.n700)
            Text("Inbox")
                .font(Nocturne.Font_.inter(12.5))
                .foregroundStyle(isSelected ? Nocturne.text : Nocturne.Neutral.n500)
                .lineLimit(1)
            Spacer(minLength: 4)
            if badge > 0 {
                Text("\(badge)")
                    .font(Nocturne.Font_.meta.monospacedDigit())
                    .foregroundStyle(Nocturne.textMuted)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background(alignment: .leading) {
            if isSelected {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(Nocturne.accentSel)
                    Rectangle().fill(Nocturne.accent).frame(width: 2)
                }
            } else if isHovered {
                RoundedRectangle(cornerRadius: 6).fill(Nocturne.surface)
            }
        }
        .onHover { isHovered = $0 }
        .onTapGesture { selection.showsInbox = true }
        .keepingTodayCurrent($today, calendar: calendar)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
