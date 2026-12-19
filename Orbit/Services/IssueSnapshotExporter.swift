import Foundation
import SwiftData
import os

/// Writes `~/Library/Application Support/Orbit/Export/issues.json`: a snapshot
/// of all issues (including each issue's comments, oldest first), so the local
/// Python API can answer GETs without opening the SwiftData store and an
/// external script can read the comments straight from the file.
final class IssueSnapshotExporter {

    /// One comment of an issue. Text is exported verbatim; `Comment` has no
    /// `updatedAt`, so there is no `updated_at` key.
    struct CommentRow: Encodable {
        let id: String
        let text: String
        let createdAt: String

        enum CodingKeys: String, CodingKey {
            case id, text
            case createdAt = "created_at"
        }
    }

    struct Row: Encodable {
        let code: String
        let title: String
        let project: String
        /// The project's workspace name ("" if none).
        let workspace: String
        let details: String
        let solution: String
        let status: String
        let priority: Int
        let dueDate: String?
        let labels: [String]
        let createdAt: String
        let updatedAt: String
        /// Oldest first; always encoded (empty array when there are none).
        let comments: [CommentRow]

        enum CodingKeys: String, CodingKey {
            case code, title, project, workspace, details, solution, status, priority, labels
            case dueDate = "due_date"
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case comments
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(code, forKey: .code)
            try c.encode(title, forKey: .title)
            try c.encode(project, forKey: .project)
            try c.encode(workspace, forKey: .workspace)
            try c.encode(details, forKey: .details)
            try c.encode(solution, forKey: .solution)
            try c.encode(status, forKey: .status)
            try c.encode(priority, forKey: .priority)
            try c.encode(dueDate, forKey: .dueDate)   // explicit null when there is no date
            try c.encode(labels, forKey: .labels)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(updatedAt, forKey: .updatedAt)
            try c.encode(comments, forKey: .comments)
        }
    }

    static let logger = Logger(subsystem: "com.fran.Orbit", category: "IssueSnapshotExporter")

    static var defaultExportURL: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orbit/Export/issues.json")
        #else
        // iOS has no home directory: use the app's own Application Support.
        ContainerFactory.dedicatedStoreURL().deletingLastPathComponent()
            .appendingPathComponent("Export/issues.json")
        #endif
    }

    let exportURL: URL

    /// Last content written: if unchanged, the file is not written again.
    private var lastWritten: Data?

    init(exportURL: URL = IssueSnapshotExporter.defaultExportURL) {
        self.exportURL = exportURL
    }

    /// Exports all issues in the context. Returns true if it wrote the file.
    @discardableResult
    func export(from context: ModelContext) -> Bool {
        do {
            let data = try Self.snapshotData(from: context)
            if data == lastWritten, FileManager.default.fileExists(atPath: exportURL.path) { return false }
            try write(data)
            lastWritten = data
            return true
        } catch {
            Self.logger.error("Could not export the snapshot: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Contenido

    static func snapshotData(from context: ModelContext) throws -> Data {
        let issues = try context.fetch(FetchDescriptor<Issue>())
        let rows = issues
            .sorted {
                $0.createdAt == $1.createdAt ? $0.code < $1.code : $0.createdAt < $1.createdAt
            }
            .map(row(for:))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    static func row(for issue: Issue) -> Row {
        Row(code: issue.code,
            title: issue.title,
            project: issue.project?.name ?? "",
            workspace: issue.project?.workspace?.name ?? "",
            details: issue.details,
            solution: issue.solution,
            status: issue.status.rawValue,
            priority: issue.priority.rawValue,
            dueDate: issue.dueDate.map(localDateString),
            labels: issue.unwrappedLabels.map(\.name),
            createdAt: isoString(issue.createdAt),
            updatedAt: isoString(issue.updatedAt),
            comments: (issue.comments ?? []).live
                .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString
                                                        : $0.createdAt < $1.createdAt }
                .map { CommentRow(id: $0.id.uuidString, text: $0.text, createdAt: isoString($0.createdAt)) })
    }

    /// "YYYY-MM-DD" in the local calendar (inverse of `InboxImporter.parseLocalDate`).
    static func localDateString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// ISO-8601 UTC without fractions, e.g. "2026-11-06T09:00:00Z".
    static func isoString(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    // MARK: - Atomic write

    private func write(_ data: Data) throws {
        try AtomicFileWriter.write(data, to: exportURL)
    }
}

/// Temp file in the same folder + replace: the Python reader never sees a half-written file.
enum AtomicFileWriter {
    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent   // "issues", "structure"
        let tmp = dir.appendingPathComponent(".\(base)-\(UUID().uuidString).tmp")
        try data.write(to: tmp)
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
