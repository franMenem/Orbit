import Foundation
import SwiftData
import os

/// Writes `~/Library/Application Support/Orbit/Export/structure.json`: a snapshot
/// of workspaces and their projects (with issue counts and code prefixes), so the
/// local Python API can resolve names without opening the SwiftData store.
/// Same mechanism as `IssueSnapshotExporter`: atomic write, skipped if unchanged.
final class StructureSnapshotExporter {

    struct ProjectRow: Encodable {
        let id: String
        let name: String
        let details: String
        let createdAt: String
        let issueCount: Int
        let codePrefix: String

        enum CodingKeys: String, CodingKey {
            case id, name, details
            case createdAt = "created_at"
            case issueCount = "issue_count"
            case codePrefix = "code_prefix"
        }
    }

    struct WorkspaceRow: Encodable {
        let id: String
        let name: String
        let details: String
        let accentHex: String
        let createdAt: String
        let projects: [ProjectRow]

        enum CodingKeys: String, CodingKey {
            case id, name, details, projects
            case accentHex = "accent_hex"
            case createdAt = "created_at"
        }
    }

    private struct Root: Encodable {
        let workspaces: [WorkspaceRow]
    }

    static let logger = Logger(subsystem: "com.fran.Orbit", category: "StructureSnapshotExporter")

    static var defaultExportURL: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orbit/Export/structure.json")
        #else
        // iOS has no home directory: use the app's own Application Support.
        ContainerFactory.dedicatedStoreURL().deletingLastPathComponent()
            .appendingPathComponent("Export/structure.json")
        #endif
    }

    let exportURL: URL

    /// Last content written: if unchanged, the file is not written again.
    private var lastWritten: Data?

    init(exportURL: URL = StructureSnapshotExporter.defaultExportURL) {
        self.exportURL = exportURL
    }

    /// Returns true if it wrote the file.
    @discardableResult
    func export(from context: ModelContext) -> Bool {
        do {
            let data = try Self.snapshotData(from: context)
            if data == lastWritten, FileManager.default.fileExists(atPath: exportURL.path) { return false }
            try AtomicFileWriter.write(data, to: exportURL)
            lastWritten = data
            return true
        } catch {
            Self.logger.error("Could not export the structure: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Content

    static func snapshotData(from context: ModelContext) throws -> Data {
        let workspaces = try context.fetch(FetchDescriptor<Workspace>()).live
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .map(row(for:))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Root(workspaces: workspaces))
    }

    static func row(for workspace: Workspace) -> WorkspaceRow {
        let projects = workspace.unwrappedProjects
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .map { project in
                ProjectRow(id: project.id.uuidString,
                           name: project.name,
                           details: project.details,
                           createdAt: IssueSnapshotExporter.isoString(project.createdAt),
                           issueCount: project.unwrappedIssues.count,
                           codePrefix: Issue.codePrefix(forProjectName: project.name))
            }
        return WorkspaceRow(id: workspace.id.uuidString,
                            name: workspace.name,
                            details: workspace.details,
                            accentHex: workspace.accentHex,
                            createdAt: IssueSnapshotExporter.isoString(workspace.createdAt),
                            projects: projects)
    }
}
