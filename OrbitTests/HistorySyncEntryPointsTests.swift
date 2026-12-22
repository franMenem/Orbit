#if os(macOS)
import Testing
@testable import Orbit

/// Where the history sync window is opened from. Only the command palette has
/// logic worth testing; nothing here builds the window or its model.
@MainActor
struct HistorySyncEntryPointsTests {

    private static let title = "Sincronizar historial…"

    private func command(query: String, appActions: AppActions) -> PaletteCommand? {
        CommandRegistry.build(query: query, selection: Selection(), appActions: appActions, workspaces: [])
            .first { $0.title == Self.title }
    }

    @Test func paletteOffersTheSyncCommand() throws {
        let appActions = AppActions()
        let command = try #require(command(query: "", appActions: appActions))
        #expect(command.subtitle == "Historial de clientes → Neon")
        #expect(command.icon == "arrow.triangle.2.circlepath")
        #expect(!appActions.showHistorySync)

        command.action()

        #expect(appActions.showHistorySync)
    }

    @Test func paletteFiltersTheSyncCommandByQuery() {
        let appActions = AppActions()

        #expect(command(query: "sinc", appActions: appActions) != nil)
        #expect(command(query: "board", appActions: appActions) == nil)
    }
}
#endif
