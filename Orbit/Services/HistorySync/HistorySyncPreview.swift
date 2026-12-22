import Foundation

/// The JSON preview printed by the history sync script: what an upload would
/// change, workspace by workspace, and what blocks it.
nonisolated struct HistorySyncPreview: Decodable, Equatable, Sendable {
    let host: String
    let hash: String
    let pendingInbox: Int
    let snapshotLatest: Date?
    let warnings: [String]
    let purges: [Purge]
    let workspaces: [Workspace]

    enum CodingKeys: String, CodingKey {
        case host, hash, warnings, purges, workspaces
        case pendingInbox = "pending_inbox"
        case snapshotLatest = "snapshot_latest"
    }

    nonisolated struct Purge: Decodable, Equatable, Sendable {
        let workspace: String
        let rows: Int
        let inNeon: Bool

        enum CodingKeys: String, CodingKey {
            case workspace, rows
            case inNeon = "in_neon"
        }
    }

    nonisolated struct Counts: Decodable, Equatable, Sendable {
        let insert, update, delete, unchanged: Int
    }

    /// Has no `id`: (project, code) can repeat in `noNote`, so views iterate by index.
    nonisolated struct Row: Decodable, Equatable, Sendable {
        let project, code, title, status: String
        let priority: Int?
        let clientNote: String?
        let clientNoteAt: Date?
        let createdAt, updatedAt: Date?

        enum CodingKeys: String, CodingKey {
            case project, code, title, status, priority
            case clientNote = "client_note"
            case clientNoteAt = "client_note_at"
            case createdAt = "created_at"
            case updatedAt = "updated_at"
        }
    }

    nonisolated struct SensitiveHit: Decodable, Equatable, Sendable {
        let project, code: String
        let fields, kinds: [String]
        let allowed: Bool
    }

    nonisolated struct Workspace: Decodable, Equatable, Sendable, Identifiable {
        let workspace: String
        let blocked: Bool
        let reasons, warnings: [String]
        let lastSyncedAt, snapshotLatest: Date?
        let hash: String
        let counts: Counts
        let inserts, updates, deletes, noNote: [Row]
        let sensitive: [SensitiveHit]

        var id: String { workspace }

        enum CodingKeys: String, CodingKey {
            case workspace, blocked, reasons, warnings, hash, counts, inserts, updates, deletes, sensitive
            case lastSyncedAt = "last_synced_at"
            case snapshotLatest = "snapshot_latest"
            case noNote = "no_note"
        }
    }

    static func decode(_ data: Data) throws -> HistorySyncPreview {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(decodeDate)
        return try decoder.decode(HistorySyncPreview.self, from: data)
    }

    /// Whether there is anything the script would accept to upload.
    var canUpload: Bool {
        pendingInbox == 0 && workspaces.contains { !$0.blocked }
    }

    /// Changes summed over the workspaces that are not blocked.
    var totals: Counts {
        let open = workspaces.filter { !$0.blocked }.map(\.counts)
        return Counts(
            insert: open.reduce(0) { $0 + $1.insert },
            update: open.reduce(0) { $0 + $1.update },
            delete: open.reduce(0) { $0 + $1.delete },
            unchanged: open.reduce(0) { $0 + $1.unchanged }
        )
    }

    /// The script writes `YYYY-MM-DDTHH:MM:SSZ`; a numeric offset and fractional
    /// seconds are accepted too.
    private static func decodeDate(from decoder: any Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        if let date = try? Date(text, strategy: .iso8601) { return date }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(text)")
    }
}
