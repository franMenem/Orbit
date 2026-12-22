#if os(macOS)
import SwiftUI
import AppKit

/// Settings section of the history sync: the folder of the agent repository.
struct HistorySyncSettingsView: View {
    @AppStorage(HistorySyncService.repoPathDefaultsKey) private var repoPath = ""

    var body: some View {
        Section("Historial de clientes") {
            Text(repoPath.isEmpty ? "Sin configurar" : repoPath)
                .font(Nocturne.Font_.control)
                .foregroundStyle(Nocturne.text)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(repoPath)
            HStack {
                Button("Elegir carpeta…", action: chooseFolder)
                Button("Quitar") { repoPath = "" }
                    .disabled(repoPath.isEmpty)
            }
            Text("Carpeta del repo del agente de mails. Orbit corre su script de sync; "
                 + "las credenciales quedan en el .env de esa carpeta.")
                .font(Nocturne.Font_.meta)
                .foregroundStyle(Nocturne.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        repoPath = url.path
    }
}
#endif
