#if os(macOS)
import SwiftUI
import AppKit

/// Settings section for notifications: two toggles and the permission status.
struct NotificationSettingsView: View {
    @AppStorage(NotificationPrefs.summaryKey) private var summaryEnabled = true
    @AppStorage(NotificationPrefs.dueKey) private var dueEnabled = true

    private let coordinator = NotificationCoordinator.shared

    private static let systemSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")

    var body: some View {
        Section("Notifications") {
            Toggle("Daily summary at 8:00", isOn: $summaryEnabled)
                .onChange(of: summaryEnabled) { coordinator.settingsChanged() }
            Toggle("Due date reminders", isOn: $dueEnabled)
                .onChange(of: dueEnabled) { coordinator.settingsChanged() }
            permissionStatus
        }
        .task { await coordinator.refreshAuthorization() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await coordinator.refreshAuthorization() }
        }
    }

    @ViewBuilder private var permissionStatus: some View {
        switch coordinator.authorization {
        case .authorized:
            statusText("Notifications are allowed")
        case .denied:
            statusText("Notifications are turned off for Orbit")
            Button("Open System Settings", action: openSystemSettings)
        case .notDetermined:
            statusText("Orbit hasn't been allowed to send notifications yet")
            // Task 1 may show that asking again displays nothing; if so, point
            // this at `openSystemSettings` instead.
            Button("Allow Notifications") { coordinator.requestPermission() }
        }
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Nocturne.textDim)
    }

    private func openSystemSettings() {
        guard let url = Self.systemSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }
}
#endif
