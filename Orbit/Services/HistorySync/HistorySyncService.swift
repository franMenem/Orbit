#if os(macOS)
import Foundation
import os

/// What to ask the history sync script to do.
nonisolated enum HistorySyncMode: Equatable, Sendable {
    /// Read-only: reports what an upload would change.
    case preview
    /// Writes, as long as the preview with this hash is still current.
    case upload(hash: String)
}

nonisolated enum HistorySyncError: Error, Equatable {
    /// No repository folder has been chosen.
    case notConfigured
    /// The folder has no `scripts/sync_orbit.py`.
    case scriptNotFound(String)
    /// The folder has no `.env`.
    case envFileNotFound(String)
    case uvNotFound
    case couldNotLaunch(String)
    case timedOut
    /// An upload was cancelled before it finished.
    case interrupted
    /// `message` is the tail of stderr.
    case scriptFailed(exitCode: Int32, message: String)
    /// A successful exit code without the expected JSON; `message` is the tail of stderr.
    case unexpectedOutput(message: String)

    /// Text for the window: what is wrong and what to do.
    var userMessage: String {
        switch self {
        case .notConfigured:
            "Falta la carpeta del repositorio del agente. Elegila en Ajustes."
        case .scriptNotFound(let folder):
            "No está scripts/sync_orbit.py en \(folder). Elegí en Ajustes la carpeta del repositorio del agente."
        case .envFileNotFound(let folder):
            "Falta el archivo .env en \(folder). Crealo en esa carpeta o elegí otra en Ajustes."
        case .uvNotFound:
            "No se encontró uv. Instalalo (por ejemplo, con «brew install uv») y volvé a intentar."
        case .couldNotLaunch(let reason):
            Self.appending(reason, to: "No se pudo iniciar uv. Revisá la instalación y volvé a intentar.")
        case .timedOut:
            "El script no terminó a tiempo y Orbit lo cortó."
        case .interrupted:
            "La subida se interrumpió antes de terminar."
        case .scriptFailed(let exitCode, let message):
            Self.appending(
                message,
                to: "El script terminó con un error (código \(exitCode)). Corregí el problema y volvé a intentar."
            )
        case .unexpectedOutput(let message):
            Self.appending(
                message,
                to: "El script no devolvió el resultado esperado. Revisá que el repositorio del agente "
                    + "esté actualizado y volvé a intentar."
            )
        }
    }

    private static func appending(_ detail: String, to text: String) -> String {
        detail.isEmpty ? text : "\(text)\n\n\(detail)"
    }
}

nonisolated struct HistorySyncRun: Equatable, Sendable {
    let preview: HistorySyncPreview
    let hasBlockedWorkspaces: Bool
}

/// Runs the history sync script of the agent repository through `uv` and reads
/// its result. It only checks that the repository's files exist: it never opens
/// the `.env`, which `uv` hands to the script.
nonisolated struct HistorySyncService: Sendable {
    static let repoPathDefaultsKey = "historySync.agentRepoPath"

    /// Where `uv` is usually installed. An app opened from Finder doesn't
    /// inherit the shell's `PATH`, so these are checked in order.
    static let uvCandidates = [
        "/opt/homebrew/bin/uv",
        "/usr/local/bin/uv",
        "~/.local/bin/uv",
        "~/.cargo/bin/uv",
    ]

    private static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    private static let stderrTailLength = 4000
    private static let log = Logger(subsystem: "com.fran.Orbit", category: "HistorySync")

    private let runner: any CommandRunning
    private let repoPath: @Sendable () -> String?
    private let exportFolder: URL
    private let baseEnvironment: [String: String]
    private let fileExists: @Sendable (String) -> Bool
    private let isExecutable: @Sendable (String) -> Bool
    private let homeDirectory: String

    init(
        runner: any CommandRunning = ProcessCommandRunner(),
        repoPath: @escaping @Sendable () -> String?,
        exportFolder: URL,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.runner = runner
        self.repoPath = repoPath
        self.exportFolder = exportFolder
        self.baseEnvironment = baseEnvironment
        self.fileExists = fileExists
        self.isExecutable = isExecutable
        self.homeDirectory = homeDirectory
    }

    static func timeout(for mode: HistorySyncMode) -> Duration {
        switch mode {
        case .preview: .seconds(120)
        // Long, so a write in progress is only cut off if it is really stuck.
        case .upload: .seconds(600)
        }
    }

    static func arguments(for mode: HistorySyncMode) -> [String] {
        let script = ["run", "--env-file", ".env", "python", "-m", "scripts.sync_orbit"]
        return switch mode {
        case .preview: script + ["--dry-run", "--json"]
        case .upload(let hash): script + ["--json", "--yes", hash]
        }
    }

    func makeRequest(for mode: HistorySyncMode) throws -> CommandRequest {
        // The hash comes from the script's output and goes back to it as an
        // argument: it must not be read as a flag or as nothing.
        if case .upload(let hash) = mode,
           hash.isEmpty || hash.hasPrefix("-") || hash.contains(where: \.isWhitespace) {
            throw HistorySyncError.unexpectedOutput(message: "")
        }

        let typedPath = repoPath()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !typedPath.isEmpty else { throw HistorySyncError.notConfigured }

        let repo = URL(filePath: expandingTilde(typedPath), directoryHint: .isDirectory)
        guard fileExists(repo.appending(path: "scripts/sync_orbit.py").path) else {
            throw HistorySyncError.scriptNotFound(repo.path)
        }
        guard fileExists(repo.appending(path: ".env").path) else {
            throw HistorySyncError.envFileNotFound(repo.path)
        }
        guard let uv = Self.uvCandidates.lazy.map(expandingTilde).first(where: isExecutable) else {
            throw HistorySyncError.uvNotFound
        }

        let executable = URL(filePath: uv, directoryHint: .notDirectory)
        var environment = baseEnvironment
        // A variable of the process wins over the same one in `--env-file`.
        environment["ORBIT_EXPORT_PATH"] = exportFolder.path
        environment["PATH"] = path(startingWith: executable.deletingLastPathComponent().path)

        return CommandRequest(
            executable: executable,
            arguments: Self.arguments(for: mode),
            directory: repo,
            environment: environment,
            timeout: Self.timeout(for: mode)
        )
    }

    /// Exit code 2 means some workspaces were blocked, but `uv` and the argument
    /// parser use it for their own errors too: 0 and 2 only count as success if
    /// stdout is the expected JSON.
    static func interpret(_ result: CommandResult) throws -> HistorySyncRun {
        guard result.exitCode == 0 || result.exitCode == 2 else {
            throw HistorySyncError.scriptFailed(exitCode: result.exitCode, message: tail(of: result.stderr))
        }
        guard let preview = try? HistorySyncPreview.decode(result.stdout) else {
            throw HistorySyncError.unexpectedOutput(message: tail(of: result.stderr))
        }
        return HistorySyncRun(preview: preview, hasBlockedWorkspaces: result.exitCode == 2)
    }

    /// Throws `HistorySyncError`, or `CancellationError` if the calling task is cancelled.
    func run(_ mode: HistorySyncMode) async throws -> HistorySyncRun {
        let request = try makeRequest(for: mode)
        // Never the hash, the paths or anything the script printed.
        let name = switch mode {
        case .preview: "preview"
        case .upload: "upload"
        }
        let start = ContinuousClock.now

        let result: CommandResult
        do {
            result = try await runner.run(request)
        } catch let error as CancellationError {
            let elapsed = String(describing: ContinuousClock.now - start)
            Self.log.info("History sync \(name, privacy: .public) cancelled after \(elapsed, privacy: .public)")
            throw error
        } catch let error as CommandError {
            let elapsed = String(describing: ContinuousClock.now - start)
            switch error {
            case .timedOut:
                Self.log.error("History sync \(name, privacy: .public) timed out after \(elapsed, privacy: .public)")
                throw HistorySyncError.timedOut
            case .couldNotLaunch(let reason):
                Self.log.error("History sync \(name, privacy: .public) could not launch")
                throw HistorySyncError.couldNotLaunch(reason)
            }
        }

        let elapsed = String(describing: ContinuousClock.now - start)
        Self.log.info(
            "History sync \(name, privacy: .public): exit \(result.exitCode) in \(elapsed, privacy: .public)"
        )
        return try Self.interpret(result)
    }

    private func expandingTilde(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        return homeDirectory + path.dropFirst()
    }

    private func path(startingWith directory: String) -> String {
        var inherited = baseEnvironment["PATH"] ?? ""
        if inherited.isEmpty { inherited = Self.systemPath }
        guard inherited.split(separator: ":").first.map(String.init) != directory else { return inherited }
        return "\(directory):\(inherited)"
    }

    private static func tail(of stderr: Data) -> String {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.suffix(stderrTailLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
