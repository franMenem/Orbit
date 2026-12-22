import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

@main
struct OrbitApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(OrbitAppDelegate.self) private var appDelegate
    #endif
    @State private var appActions = AppActions()

    init() {
        #if os(macOS)
        // OrbitTests uses the app as its test host: under XCTest we show no
        // windows or Dock icon (the app runs invisibly for the duration of the test run).
        if InboxImporter.isRunningUnderTests {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup(id: MainWindowOpener.windowID) {
            ThemedRoot {
                RootSplitView()
                    .environment(appActions)
            }
        }
        .modelContainer(ContainerFactory.make())
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .commands {
            OrbitCommands(actions: appActions)
        }
        #endif

        #if os(macOS)
        Settings {
            ThemedRoot {
                ThemeSettingsView()
            }
        }
        #endif
    }
}

/// Resolves the selected theme (`@AppStorage("theme")`) into a palette, publishes it
/// to `ThemeStore`, and forces the matching native appearance so menus, alerts,
/// popovers and text editors agree with the palette.
private struct ThemedRoot<Content: View>: View {
    @AppStorage("theme") private var themeRaw = ThemeKind.system.rawValue
    @Environment(\.colorScheme) private var systemScheme
    @ViewBuilder var content: () -> Content

    private var kind: ThemeKind { ThemeKind(rawValue: themeRaw) ?? .system }
    private var resolved: Palette { kind.palette(systemScheme: systemScheme) }

    var body: some View {
        // ThemeStore seeds its palette from UserDefaults in its init, so the first
        // frame is already right. onAppear/onChange are the live updaters for later
        // switches and system appearance changes (state is never mutated in body).
        content()
            .background(Nocturne.bg.ignoresSafeArea())
            .preferredColorScheme(kind == .system ? nil : resolved.colorScheme)
            .onAppear { apply() }
            .onChange(of: themeRaw) { apply() }
            .onChange(of: systemScheme) { apply() }
    }

    private func apply() {
        ThemeStore.shared.palette = resolved
    }
}

#if os(macOS)
struct ThemeSettingsView: View {
    @AppStorage("theme") private var themeRaw = ThemeKind.system.rawValue

    var body: some View {
        Form {
            Picker("Theme", selection: $themeRaw) {
                ForEach(ThemeKind.allCases) { kind in
                    Text(kind.displayName).tag(kind.rawValue)
                }
            }
            .pickerStyle(.inline)

            NotificationSettingsView()

            HistorySyncSettingsView()
        }
        .padding(20)
        .frame(width: 320)
    }
}
#endif
