import SwiftUI
import SwiftData
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Combine

// MARK: - Day clock

/// Keeps `today` current: recalculated when the calendar day changes and when
/// the app becomes active again (a Mac that slept across midnight).
private struct DayClock: ViewModifier {
    @Binding var today: DayStamp
    let calendar: Calendar

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: Self.appDidBecomeActive)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main)) { _ in refresh() }
    }

    #if canImport(AppKit)
    private static let appDidBecomeActive = NSApplication.didBecomeActiveNotification
    #else
    private static let appDidBecomeActive = UIApplication.didBecomeActiveNotification
    #endif

    private func refresh() {
        let now = DayStamp(Date(), calendar: calendar)
        if now != today { today = now }
    }
}

extension View {
    /// Updates `today` whenever the day changes or the app becomes active.
    func keepingTodayCurrent(_ today: Binding<DayStamp>, calendar: Calendar) -> some View {
        modifier(DayClock(today: today, calendar: calendar))
    }
}

// MARK: - InboxView

/// Central column for the due-date Inbox: open tickets with a due date, grouped
/// by how soon they are due. Built like `IssueListView` (ScrollView + LazyVStack
/// with pinned headers), not `List`, so the selection is the theme's, not system blue.
struct InboxView: View {
    @Query private var allIssues: [Issue]
    @Environment(Selection.self) private var selection

    private let calendar = Calendar.autoupdatingCurrent
    @State private var today = DayStamp(Date(), calendar: Calendar.autoupdatingCurrent)
    @FocusState private var listFocused: Bool
    /// The ticket the delete dialog is open for (see `issueDeleteDialog`).
    @State private var issuePendingDelete: Issue?

    var body: some View {
        let live = allIssues.live
        let items = live.compactMap { DueSoonItem.from($0, calendar: calendar) }
        let sections = DueSoon.sections(items, today: today, calendar: calendar)
        // `uniqueKeysWithValues` would trap if the importer left a repeated id.
        let issuesByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        VStack(spacing: 0) {
            header
            if sections.isEmpty {
                ContentUnavailableView("Nada por vencer", systemImage: "tray")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(sections, id: \.bucket) { section in
                                Section {
                                    ForEach(section.items, id: \.issueID) { item in
                                        if let issue = issuesByID[item.issueID] {
                                            InboxRow(issue: issue, item: item, today: today, calendar: calendar)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 1)
                                                .contentShape(Rectangle())
                                                .id(issue.id)
                                                .onTapGesture {
                                                    selection.selectedIssue = issue
                                                    listFocused = true
                                                }
                                                .issueRowMenu(for: issue, pending: $issuePendingDelete)
                                        }
                                    }
                                } header: {
                                    sectionHeader(section)
                                }
                            }
                        }
                    }
                    .focusable()
                    .focused($listFocused)
                    .focusEffectDisabled()
                    #if os(macOS)
                    .onMoveCommand { direction in
                        switch direction {
                        case .up: moveSelection(.previous, sections: sections, issuesByID: issuesByID)
                        case .down: moveSelection(.next, sections: sections, issuesByID: issuesByID)
                        default: break
                        }
                    }
                    .onDeleteCommand {
                        if let issue = selection.selectedIssue, issue.isLive {
                            issuePendingDelete = issue
                        }
                    }
                    #endif
                    // Keep the selected ticket in view while moving with the keys.
                    .onChange(of: selection.selectedIssue, initial: true) {
                        guard let id = selection.selectedIssue?.id, issuesByID[id] != nil else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    // Focus moves to the list only on a real selection change (not on the
                    // initial run), so a rebuilt list doesn't steal focus from the detail panel.
                    .onChange(of: selection.selectedIssue) {
                        guard let id = selection.selectedIssue?.id, issuesByID[id] != nil else { return }
                        listFocused = true
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Nocturne.bg)
        .keepingTodayCurrent($today, calendar: calendar)
        .issueDeleteDialog(pending: $issuePendingDelete)
    }

    /// Moves the selection one visible row up/down, in display order
    /// (section order, then row order), skipping rows with no live issue.
    private func moveSelection(_ step: ListStep, sections: [DueSoonSection], issuesByID: [UUID: Issue]) {
        let order = sections.flatMap(\.items).map(\.issueID).filter { issuesByID[$0] != nil }
        guard let id = IssueListNavigation.neighbor(of: selection.selectedIssue?.id, in: order, step: step),
              let issue = issuesByID[id] else { return }
        selection.selectedIssue = issue
    }

    private var header: some View {
        HStack {
            Text("Inbox")
                .font(Nocturne.Font_.projectTitle)
                .foregroundStyle(Nocturne.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Nocturne.divider).frame(height: 1)
        }
    }

    private func sectionHeader(_ section: DueSoonSection) -> some View {
        HStack(spacing: 6) {
            Text(section.bucket.title)
                .font(Nocturne.Font_.control)
                .foregroundStyle(section.bucket == .overdue ? Nocturne.urgent : Nocturne.textMuted)
            Text("\(section.items.count)")
                .font(Nocturne.Font_.meta)
                .foregroundStyle(Nocturne.textDim)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Nocturne.bg)   // opaque: rows scroll under the pinned header
    }
}

// MARK: - InboxRow

private struct InboxRow: View {
    let issue: Issue
    let item: DueSoonItem
    let today: DayStamp
    let calendar: Calendar
    @Environment(Selection.self) private var selection
    @State private var isHovered = false

    private var isSelected: Bool {
        selection.selectedIssue?.persistentModelID == issue.persistentModelID
    }

    var body: some View {
        // The MCP importer can delete the issue while this row is still on screen.
        if issue.isLive { liveBody }
    }

    @ViewBuilder
    private var liveBody: some View {
        let overdue = DueSoon.bucket(for: item.dueDay, today: today, calendar: calendar) == .overdue
        HStack(spacing: DS.Space.sm) {
            Image(systemName: issue.status.glyph)
                .font(.system(size: 15))
                .foregroundStyle(issue.status.color)
                .frame(width: 16)

            Text(issue.code.isEmpty ? "—" : issue.code)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Nocturne.textFaint)
                .frame(minWidth: 44, alignment: .leading)

            Text(issue.title.isEmpty ? "Untitled" : issue.title)
                .font(Nocturne.Font_.rowTitle)
                .foregroundStyle(issue.title.isEmpty ? Nocturne.textDim : Nocturne.text)
                .italic(issue.title.isEmpty)
                .lineLimit(1)

            Text(issue.project?.name ?? "")
                .font(Nocturne.Font_.meta)
                .foregroundStyle(Nocturne.textDim)
                .lineLimit(1)

            Spacer(minLength: DS.Space.sm)

            Text(DueSoon.relativeText(for: item.dueDay, today: today, calendar: calendar))
                .font(Nocturne.Font_.meta)
                .foregroundStyle(overdue ? Nocturne.urgent : Nocturne.textDim)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .center)
        .contentShape(Rectangle())
        .background(
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Nocturne.Radius.row)
                    .fill(isSelected ? Nocturne.accentSel : (isHovered ? Nocturne.surface : Color.clear))
                if isSelected {
                    Rectangle().fill(Nocturne.accent).frame(width: 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Nocturne.Radius.row))
        )
        .animation(.easeInOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
