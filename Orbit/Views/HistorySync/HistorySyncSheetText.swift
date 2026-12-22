#if os(macOS)
import Foundation

/// The presentation decisions of the history sync window: what to show and how
/// to word it. Kept apart from the view so they can be tested.
enum HistorySyncSheetText {
    static let blockedMark = "Bloqueado: no se sincroniza; Neon conserva su última copia"

    /// The row lists of a workspace, in the order they are shown.
    enum GroupKind: CaseIterable {
        case inserts, updates, deletes, noNote

        var title: String {
            switch self {
            case .inserts: "Se agregan"
            case .updates: "Cambian"
            case .deletes: "Se borran"
            case .noNote: "No copiadas: sin nota [client]"
            }
        }

        /// Only the rows that get copied have a note worth reading.
        var showsNotes: Bool { self == .inserts || self == .updates }

        /// Collapsed by default: these rows don't change anything.
        var isCollapsible: Bool { self == .noNote }
    }

    struct Group {
        let kind: GroupKind
        let rows: [HistorySyncPreview.Row]
    }

    /// The groups of a workspace that have rows.
    static func groups(of workspace: HistorySyncPreview.Workspace) -> [Group] {
        GroupKind.allCases.compactMap { kind in
            let rows = switch kind {
            case .inserts: workspace.inserts
            case .updates: workspace.updates
            case .deletes: workspace.deletes
            case .noNote: workspace.noNote
            }
            return rows.isEmpty ? nil : Group(kind: kind, rows: rows)
        }
    }

    static func pendingInboxNotice(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "El Inbox de Orbit tiene \(count) archivo(s) sin importar o fallidos (revisá Inbox/Failed). "
            + "No se puede subir."
    }

    /// Short date and time, in the user's locale and time zone.
    static func date(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }

    static func latestActivity(_ latest: Date?) -> String {
        "Actividad más reciente: \(latest.map { date($0) } ?? "sin datos")"
    }

    static func lastCopy(_ lastSyncedAt: Date?) -> String {
        "Última copia: \(lastSyncedAt.map { date($0) } ?? "nunca")"
    }

    static func counts(_ counts: HistorySyncPreview.Counts) -> String {
        "Se agregan \(counts.insert) · Cambian \(counts.update) · Se borran \(counts.delete) "
            + "· Sin cambios \(counts.unchanged)"
    }

    /// The same totals once the upload is done.
    static func uploadedCounts(_ counts: HistorySyncPreview.Counts) -> String {
        "Agregadas \(counts.insert) · Cambiadas \(counts.update) · Borradas \(counts.delete) "
            + "· Sin cambios \(counts.unchanged)"
    }

    static func sensitiveStatus(allowed: Bool) -> String {
        allowed ? "copiada" : "afuera"
    }

    static func sensitive(_ hit: HistorySyncPreview.SensitiveHit) -> String {
        [
            "\(hit.project) \(hit.code)",
            hit.fields.joined(separator: ", "),
            hit.kinds.joined(separator: ", "),
            sensitiveStatus(allowed: hit.allowed),
        ].joined(separator: " · ")
    }

    static func uploadedTitle(host: String) -> String {
        "Subido a \(host)"
    }

    /// The workspaces an upload left out, when the script reported any.
    static func blockedNames(in run: HistorySyncRun) -> [String] {
        guard run.hasBlockedWorkspaces else { return [] }
        return run.preview.workspaces.filter(\.blocked).map(\.workspace)
    }
}
#endif
