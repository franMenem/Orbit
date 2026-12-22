#if os(macOS)
import SwiftUI

struct OrbitCommands: Commands {
    let actions: AppActions
    @AppStorage("theme") private var themeRaw = ThemeKind.system.rawValue
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Commands is the only place that sees `openWindow` outside a view; keep it
        // for the notification-tap fallback (see `MainWindowOpener`).
        let _ = MainWindowOpener.shared.register { openWindow(id: MainWindowOpener.windowID) }

        // File menu — replaces default "New" group
        CommandGroup(replacing: .newItem) {
            Button("New Issue") {
                actions.createIssueSignal = true
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Project") {
                actions.createProjectSignal = true
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("New Workspace") {
                actions.createWorkspaceSignal = true
            }

            Divider()

            Button("Sincronizar historial…") {
                actions.showHistorySync = true
                // The sheet hangs from a main window.
                MainWindowOpener.shared.bringForwardOrOpen()
            }
        }

        // Replaces the system "Toggle Sidebar" item (no NavigationSplitView any more).
        CommandGroup(replacing: .sidebar) {
            Button("Toggle Sidebar") {
                actions.toggleSidebarSignal = true
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
        }

        // View menu — inserted into the system View menu (a CommandMenu("View") would create a duplicate)
        CommandGroup(before: .toolbar) {
            Button("List") {
                actions.pendingMode = .list
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("Board") {
                actions.pendingMode = .board
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("Timeline") {
                actions.pendingMode = .timeline
            }
            .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button("Search") {
                actions.focusSearchSignal = true
            }
            .keyboardShortcut("f", modifiers: .command)

            Button("Command Palette") {
                actions.showCommandPalette = true
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            Picker("Theme", selection: $themeRaw) {
                ForEach(ThemeKind.allCases) { kind in
                    Text(kind.displayName).tag(kind.rawValue)
                }
            }
        }
    }
}
#endif
