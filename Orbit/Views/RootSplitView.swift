import SwiftUI
import SwiftData

/// Shell 1b "Stage": two-column root shell (sidebar + content). The detail
/// view is no longer a third NavigationSplitView column — it's an overlaid
/// panel (see `DetailPanelOverlay` below) that slides in from the trailing
/// edge whenever an issue is selected. The SINGLE owner of all shared
/// @Observable state. Holds each shared object as @State and injects it once
/// via .environment. Children NEVER instantiate these objects — they read
/// via @Environment(Type.self).
struct RootSplitView: View {
    @State private var selection = Selection()
    @State private var filterState = FilterState()
    @State private var cloudStatus = iCloudStatus()
    @Environment(AppActions.self) private var appActions  // owned by OrbitApp
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    #if os(macOS)
    /// This view's host window; needed to know whether a sheet is attached.
    @State private var hostWindow: NSWindow?
    #endif
    @AppStorage("theme") private var themeRaw = ThemeKind.system.rawValue
    /// Sidebar visibility, owned here so the TitleBar toggle drives it (the
    /// "Toggle Sidebar" menu command, ⌃⌘S, signals through AppActions).
    @State private var sidebarVisible = true
    /// Expanded workspaces, owned here so they survive hiding the sidebar.
    @State private var sidebarExpansion = SidebarExpansion()
    /// Hover-revealed traffic lights: shared by the TitleBar (logo slide) and WindowConfigurator.
    @State private var chrome = TitleBarChrome()
    /// User-resizable sidebar width, persisted.
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = SidebarMetrics.defaultWidth

    /// Opens the ticket of a tapped notice. Only the active window without an attached
    /// sheet/dialog takes it (the store hands it out once); the others leave it alone.
    private func consumeNotificationTap() {
        let pending = PendingNotificationTap.shared
        guard pending.issueID != nil, appearsActive else { return }
        #if os(macOS)
        guard let hostWindow, hostWindow.attachedSheet == nil else { return }
        #endif
        guard let id = pending.consume() else { return }
        if let issue = resolveTappedIssue(id, in: modelContext) {
            selection.reveal(issue)
        }
    }

    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.2)) {
            sidebarVisible.toggle()
        }
    }

    /// Workspace that owns the current selection — drives the centered
    /// titlebar label. Falls back across project/saved-view selection since
    /// the two are mutually exclusive (see `Selection`).
    private var selectedWorkspaceName: String? {
        let project = selection.selectedProject.flatMap { $0.isLive ? $0 : nil }
        let view = selection.selectedSavedView.flatMap { $0.isLive ? $0 : nil }
        return project?.workspace?.name ?? view?.workspace?.name
    }

    #if os(macOS)
    /// Native appearance of the window chrome. nil = follow the system.
    private var forcedAppearance: NSAppearance? {
        switch ThemeKind(rawValue: themeRaw) ?? .system {
        case .system: nil
        default: NSAppearance(named: ThemeStore.shared.palette.colorScheme == .dark ? .darkAqua : .aqua)
        }
    }
    #endif

    var body: some View {
        @Bindable var actions = appActions
        VStack(spacing: 0) {
            TitleBar(
                workspaceName: selectedWorkspaceName,
                chrome: chrome,
                onToggleSidebar: toggleSidebar,
                onCommandPalette: { appActions.showCommandPalette = true }
            )
            if cloudStatus.showOfflineBanner, case let .unavailable(reason) = cloudStatus.status {
                OfflineBanner(reason: reason)
            }
            ZStack(alignment: .trailing) {
                // Custom two-column layout instead of NavigationSplitView: on
                // macOS 26 the system sidebar is a floating, inset, rounded glass
                // panel that cannot be turned into a flat column.
                HStack(spacing: 0) {
                    if sidebarVisible {
                        SidebarView(expansion: $sidebarExpansion)
                            .frame(width: sidebarWidth)
                            .overlay(alignment: .trailing) {
                                SidebarResizeHandle(width: $sidebarWidth)
                            }
                            .transition(.move(edge: .leading))
                            .zIndex(1)
                    }
                    ContentPaneView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipped()

                DetailPanelOverlay()
            }
        }
        #if os(macOS)
        // Let our TitleBar occupy the top of the window (under the traffic
        // lights) instead of sitting below the window's titlebar safe-area
        // inset, which left a second empty bar above it.
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator(background: Nocturne.bg, appearance: forcedAppearance, chrome: chrome))
        .background(WindowReader(window: $hostWindow))
        #endif
        .environment(selection)
        .environment(filterState)
        .environment(cloudStatus)
        .onChange(of: appActions.toggleSidebarSignal) { _, fired in
            guard fired else { return }
            appActions.toggleSidebarSignal = false
            toggleSidebar()
        }
        // Inbox: imports the issues left by orbit_api, on launch
        // and every time the app becomes active again.
        // Also: live Inbox watcher and Export/issues.json snapshot.
        .task {
            InboxSync.shared.importer.willDeleteIssue = { [selection] issue in
                // A `delete` from the inbox must not leave the detail panel pointing at a deleted issue.
                if selection.selectedIssue?.persistentModelID == issue.persistentModelID {
                    selection.selectedIssue = nil
                }
            }
            InboxSync.shared.importer.willDeleteProject = { [selection] project in
                selection.projectWillBeDeleted(project)
            }
            InboxSync.shared.importer.willDeleteWorkspace = { [selection] workspace in
                selection.workspaceWillBeDeleted(workspace)
            }
            InboxSync.shared.importer.didMoveProject = { [selection, filterState] project in
                // Label filters hold the OLD workspace's label ids: they would hide every issue.
                if selection.selectedProject?.persistentModelID == project.persistentModelID {
                    filterState.labelIDs = []
                }
            }
            InboxSync.shared.startFromUI(context: modelContext)
            NotificationCoordinator.shared.start(context: modelContext)
        }
        // Tapped notice: retry whenever something that blocked it may have changed.
        .onAppear { consumeNotificationTap() }
        .onChange(of: PendingNotificationTap.shared.issueID) { consumeNotificationTap() }
        .onChange(of: appearsActive) { consumeNotificationTap() }
        #if os(macOS)
        .onChange(of: hostWindow) { consumeNotificationTap() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
            guard let window = note.object as? NSWindow, window === hostWindow else { return }
            // The sheet is still attached while the notification is delivered.
            DispatchQueue.main.async { consumeNotificationTap() }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !InboxImporter.isRunningUnderTests { InboxSync.shared.importNow() }
        }
        .sheet(isPresented: $actions.showCommandPalette) {
            // Width is owned by CommandPaletteView itself (420px per the
            // Nocturne sheet spec) — no outer frame override here.
            CommandPaletteView()
        }
        #if os(macOS)
        .sheet(isPresented: $actions.showHistorySync) {
            HistorySyncSheet(model: .shared)
        }
        #endif
    }
}

// MARK: - Detail Panel Overlay
//
// Shell 1b "Stage" (README §"Detail panel"): the detail is no longer the
// third column of the NavigationSplitView — it is a 540px panel that slides in
// from the right edge over a semi-transparent backdrop. Close = click
// on the backdrop, "Close" button inside IssueDetailView, or Escape.
//
// Source of truth for the panel state: `selection.selectedIssue` (there is no
// additional `@State private var showDetailPanel`). The README leaves this open
// ("if selectedIssue is enough as the source of truth, note it and don't duplicate
// state") — duplicating the flag would introduce a second place to
// get out of sync with the real selection, for example when `NewIssueSheet`
// does `selection.selectedIssue = issue` on create (ContentPaneView) or when
// a row is selected from List/Board/Timeline via the `Selection`
// binding — all of those cases already open the panel for free with this approach.
private struct DetailPanelOverlay: View {
    @Environment(Selection.self) private var selection

    var body: some View {
        // The ZStack itself is ALWAYS part of the tree (it is not behind an
        // `if` at this level) so `.animation(value:)` can animate the
        // entry/exit of its conditional content without depending on
        // every call site that touches `selectedIssue` remembering to wrap in
        // `withAnimation` (List, NewIssueSheet, etc. don't).
        ZStack(alignment: .trailing) {
            if selection.selectedIssue != nil {
                Nocturne.scrim
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .transition(.opacity)

                IssueDetailView()
                    .frame(width: 540)
                    .frame(maxHeight: .infinity)
                    .shadow(color: Nocturne.shadow(0.55), radius: 30, x: -12, y: 0)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: 0.2), value: selection.selectedIssue)
        #if os(macOS)
        .onExitCommand { close() }
        #endif
    }

    private func close() {
        selection.selectedIssue = nil
    }
}

// MARK: - Title Bar
//
// Own 40px titlebar above the sidebar/content columns (paired with
// .windowStyle(.hiddenTitleBar) in OrbitApp). The native traffic lights are
// hidden by WindowConfigurator, so the bar starts flush at the leading edge.
// Close/minimize/zoom are revealed on hover of the leading corner (see
// WindowChromeController) and also stay available via ⌘W, ⌘M, ⌃⌘F and the Window menu.

private struct TitleBar: View {
    let workspaceName: String?
    let chrome: TitleBarChrome
    let onToggleSidebar: () -> Void
    let onCommandPalette: () -> Void

    var body: some View {
        ZStack {
            // Centered workspace name — independent of the leading/trailing
            // content so it stays visually centered in the window, not in
            // the remaining space after the traffic-light gutter.
            if let workspaceName {
                Text(workspaceName)
                    .font(Nocturne.Font_.meta)
                    .foregroundStyle(Nocturne.textDim)
                    .lineLimit(1)
            }

            HStack(spacing: 0) {
                // Brand + sidebar toggle: fixed in the bar, whether the sidebar is shown or not.
                HStack(spacing: 8) {
                    OrbitLogo(size: 20)
                    Text("Orbit")
                        .font(Nocturne.Font_.inter(15, .semibold))
                        .foregroundStyle(Nocturne.text)
                }
                SidebarToggleButton(action: onToggleSidebar)
                    .padding(.leading, 6)
                Spacer()
                Button(action: onCommandPalette) {
                    Text("⌘K")
                        .font(Nocturne.Font_.chip)
                        .foregroundStyle(Nocturne.textDim)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Nocturne.strongBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            // Slides right (in sync with the traffic-light fade) while they are revealed.
            .padding(.leading, chrome.revealed ? chrome.revealedInset : TitleBarChrome.restingInset)
            .padding(.trailing, 12)
        }
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        // The window has no native title bar (traffic lights hidden), so the bar
        // itself is the drag handle. Controls above it keep their own clicks.
        #if os(macOS)
        .background(Nocturne.titlebar.gesture(WindowDragGesture()))
        #else
        .background(Nocturne.titlebar)
        #endif
        .overlay(alignment: .bottom) {
            Rectangle().fill(Nocturne.border).frame(height: 1)
        }
    }
}

// MARK: - Sidebar resize

enum SidebarMetrics {
    static let minWidth: Double = 200
    static let maxWidth: Double = 320
    static let defaultWidth: Double = 232
}

/// Thin invisible strip over the sidebar's trailing divider; drag to resize.
private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var startWidth: Double?

    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .offset(x: 3)
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            #endif
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = startWidth ?? width
                        startWidth = base
                        width = min(SidebarMetrics.maxWidth,
                                    max(SidebarMetrics.minWidth, base + value.translation.width))
                    }
                    .onEnded { _ in startWidth = nil }
            )
    }
}

// MARK: - Offline Banner

private struct OfflineBanner: View {
    let reason: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 11))
                .foregroundStyle(Nocturne.textDim)
            Text("Working offline — \(reason)")
                .font(Nocturne.Font_.meta)
                .foregroundStyle(Nocturne.textDim)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Nocturne.surface)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

// MARK: - Window Reader

#if os(macOS)
/// Publishes the NSWindow that hosts the view once it is attached.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if window !== nsView.window { window = nsView.window } }
    }
}
#endif

// MARK: - Window Configurator
//
// `.windowStyle(.hiddenTitleBar)` (OrbitApp) hides the native title text and
// background, but SwiftUI still leaves the window's standard buttons and
// styleMask up to us to reason about explicitly. This grabs the underlying
// NSWindow once the view lands in the hierarchy and configures it directly:
// transparent/hidden titlebar, `.fullSizeContentView` so content (our custom
// TitleBar) extends under the traffic-light area instead of leaving a
// reserved blank strip, and explicit hiding of the close/miniaturize/zoom
// buttons so the result is deterministic.
#if os(macOS)
private struct WindowConfigurator: NSViewRepresentable {
    /// Palette ground color; passed in (rather than read inside) so a theme
    /// change re-runs `updateNSView` and repaints the window background.
    let background: Color
    /// Forced window appearance (nil = follow system), so the native titlebar/
    /// toolbar chrome matches the theme instead of the system's.
    let appearance: NSAppearance?
    let chrome: TitleBarChrome

    final class Coordinator { var controller: WindowChromeController? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(nsView.window, coordinator: context.coordinator)
        }
    }

    private func configure(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }

        window.backgroundColor = NSColor(background)
        window.appearance = appearance

        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.styleMask.insert([.closable, .miniaturizable, .resizable])
        window.isMovableByWindowBackground = false

        // The real traffic lights stay hidden until the pointer visits the header's leading corner.
        if coordinator.controller == nil {
            coordinator.controller = WindowChromeController(chrome: chrome)
        }
        coordinator.controller?.attach(to: window)
    }
}

// MARK: - Hover-revealed traffic lights
//
// Like Xcode 26: the REAL close/minimize/zoom buttons fade in at the header's
// leading edge when the pointer enters the hot zone, and the logo group slides
// right to make room.
//
// Hover detection: one NSTrackingArea (.activeAlways, explicit rect) on the
// window's content view covering [window left edge, hotWidth] x [header height].
// Tracking areas are purely geometric: the AppKit buttons sitting above the
// SwiftUI content do NOT cause an "exit" (unlike SwiftUI .onHover). The hide is
// also delayed 0.3s and re-checks the real pointer position against the zone.
//
// Positioning: AppKit lays the buttons out near the top of its (28pt) titlebar
// and relays them out on resize/key/full-screen changes. We (1) enlarge the
// titlebar container to the header height and (2) set each button's frame so its
// center sits on the header's center line at a 16pt leading inset (spacing taken
// from AppKit's own layout). This is re-applied on didResize / live resize /
// didBecomeKey / didEnter+ExitFullScreen AND on the frame-change notifications of
// the buttons' superview and the container, so AppKit relayouts get corrected.
//
// Full screen: macOS shows its own titlebar reveal there, so we step aside:
// buttons are restored to AppKit defaults and the hot zone is disabled.

#endif

@MainActor
@Observable
final class TitleBarChrome {
    static let restingInset: CGFloat = 16
    var revealed = false
    /// Leading padding of the logo group while revealed (buttons' trailing edge + 12).
    var revealedInset: CGFloat = 16 + 2 * 20 + 14 + 12
}

#if os(macOS)
@MainActor
final class WindowChromeController: NSObject {
    private let chrome: TitleBarChrome
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var trackingArea: NSTrackingArea?
    private var hideWork: DispatchWorkItem?
    private var spacing: CGFloat?
    private var isLaying = false

    private let headerHeight: CGFloat = 40
    private let leadingInset: CGFloat = 16
    private let hotWidth: CGFloat = 240
    private let fade: TimeInterval = 0.25

    init(chrome: TitleBarChrome) { self.chrome = chrome }

    private var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) ?? false }

    private var buttons: [NSButton] {
        guard let w = window else { return [] }
        return [.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
    }

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        if spacing == nil, let c = window.standardWindowButton(.closeButton),
           let m = window.standardWindowButton(.miniaturizeButton), m.frame.minX > c.frame.minX {
            spacing = m.frame.minX - c.frame.minX
        }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
            NSWindow.didChangeScreenNotification,
        ]
        for n in names {
            observers.append(nc.addObserver(forName: n, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        // AppKit relayouts of the titlebar views (frame changes) get corrected too.
        if let sv = window.standardWindowButton(.closeButton)?.superview {
            for v in [sv, sv.superview].compactMap({ $0 }) {
                v.postsFrameChangedNotifications = true
                observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.layoutButtons() }
                })
            }
        }
        // Start hidden (alpha 0 + isHidden so they can't be clicked).
        for b in buttons { b.alphaValue = 0; b.isHidden = true }
        refresh()
    }

    private func refresh() {
        guard let window else { return }
        if isFullScreen {
            // System-owned titlebar reveal: restore defaults, drop our zone.
            removeTracking()
            hideWork?.cancel()
            if chrome.revealed { chrome.revealed = false }
            for b in buttons { b.isHidden = false; b.alphaValue = 1 }
            return
        }
        installTracking(on: window)
        layoutButtons()
        if !chrome.revealed { for b in buttons where b.alphaValue == 0 { b.isHidden = true } }
    }

    // MARK: Layout

    private func layoutButtons() {
        guard let window, !isFullScreen, !isLaying,
              let close = window.standardWindowButton(.closeButton),
              let sv = close.superview else { return }
        isLaying = true
        defer { isLaying = false }

        // Do NOT resize the titlebar container: a taller container paints its own
        // backdrop (opaque band) over the SwiftUI header. Keep AppKit's geometry,
        // and defensively neutralise any backdrop views of the titlebar.
        window.titlebarAppearsTransparent = true
        if let container = sv.superview, container !== window.contentView {
            Self.clearBackdrops(in: container, keeping: close)
        }

        let gap = spacing ?? 20
        let origin = sv.convert(NSPoint(x: leadingInset, y: window.frame.height - headerHeight / 2), from: nil)
        for (i, b) in buttons.enumerated() {
            // Clamp inside the titlebar view so hit-testing keeps working.
            var y = origin.y - b.frame.height / 2
            y = min(max(y, sv.bounds.minY), sv.bounds.maxY - b.frame.height)
            let f = NSRect(x: origin.x + CGFloat(i) * gap, y: y,
                           width: b.frame.width, height: b.frame.height)
            if b.frame != f { b.frame = f }
        }
        if let zoom = buttons.last {
            let inset = leadingInset + CGFloat(buttons.count - 1) * gap + zoom.frame.width + 12
            if chrome.revealedInset != inset { chrome.revealedInset = inset }
        }
    }

    /// Hides visual-effect / filled backdrop views in the titlebar hierarchy that
    /// do not contain the traffic-light buttons.
    private static func clearBackdrops(in view: NSView, keeping button: NSView) {
        for sub in view.subviews where !button.isDescendant(of: sub) && sub !== button {
            if sub is NSVisualEffectView { sub.isHidden = true }
            sub.layer?.backgroundColor = nil
            clearBackdrops(in: sub, keeping: button)
        }
        view.layer?.backgroundColor = nil
    }

    // MARK: Hot zone

    private func installTracking(on window: NSWindow) {
        guard let cv = window.contentView else { return }
        removeTracking()
        let y = cv.isFlipped ? 0 : cv.bounds.height - headerHeight
        let rect = NSRect(x: 0, y: y, width: hotWidth, height: headerHeight)
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        cv.addTrackingArea(area)
        trackingArea = area
        // Window may open/resize with the pointer already inside the zone.
        if pointerInZone, !chrome.revealed { setRevealed(true) }
    }

    private func removeTracking() {
        if let area = trackingArea { window?.contentView?.removeTrackingArea(area) }
        trackingArea = nil
    }

    private var pointerInZone: Bool {
        guard let w = window else { return false }
        let p = w.mouseLocationOutsideOfEventStream   // window coords, origin bottom-left
        return p.x >= 0 && p.x <= hotWidth && p.y >= w.frame.height - headerHeight && p.y <= w.frame.height
    }

    @objc func mouseEntered(with event: NSEvent) {
        hideWork?.cancel()
        setRevealed(true)
    }

    @objc func mouseExited(with event: NSEvent) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pointerInZone else { return }
            self.setRevealed(false)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: Reveal / hide

    private func setRevealed(_ show: Bool) {
        guard !isFullScreen, chrome.revealed != show else { return }
        withAnimation(.easeInOut(duration: fade)) { chrome.revealed = show }
        if show {
            layoutButtons()
            for b in buttons { b.isHidden = false }
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fade
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for b in buttons { b.animator().alphaValue = show ? 1 : 0 }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.chrome.revealed else { return }
                for b in self.buttons { b.isHidden = true }
            }
        })
    }
}
#endif
