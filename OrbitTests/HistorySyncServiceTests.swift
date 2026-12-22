#if os(macOS)
import Foundation
import Testing
@testable import Orbit

/// How the history sync service builds the command and reads its result.
/// The runner and the file checks are fakes: nothing is launched or read.
struct HistorySyncServiceTests {

    // MARK: - Helpers

    private static let brewUv = "/opt/homebrew/bin/uv"
    private static let repoFiles: Set<String> = ["/tmp/agent/scripts/sync_orbit.py", "/tmp/agent/.env"]

    private func service(runner: FakeCommandRunner = FakeCommandRunner(),
                         repoPath: String? = "/tmp/agent",
                         baseEnvironment: [String: String] = ["PATH": "/usr/bin", "HOME": "/Users/x"],
                         files: Set<String> = Self.repoFiles,
                         executables: Set<String> = [Self.brewUv]) -> HistorySyncService {
        HistorySyncService(runner: runner,
                           repoPath: { repoPath },
                           exportFolder: URL(filePath: "/tmp/Export", directoryHint: .isDirectory),
                           baseEnvironment: baseEnvironment,
                           fileExists: { files.contains($0) },
                           isExecutable: { executables.contains($0) },
                           homeDirectory: "/Users/x")
    }

    private func result(_ exitCode: Int32, stdout: String = "", stderr: String = "") -> CommandResult {
        CommandResult(exitCode: exitCode, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
    }

    private var json: String { HistorySyncPreviewFixtures.preview() }

    /// Runs the preview, expects `error` and that nothing was launched.
    private func expectRejected(_ error: HistorySyncError,
                                by makeService: (FakeCommandRunner) -> HistorySyncService) async {
        let runner = FakeCommandRunner()
        let service = makeService(runner)
        await #expect(throws: error) { try await service.run(.preview) }
        #expect(runner.requests.isEmpty)
    }

    private func expectUploadRejected(hash: String) async {
        let runner = FakeCommandRunner()
        let service = service(runner: runner)
        await #expect(throws: HistorySyncError.unexpectedOutput(message: "")) {
            try await service.run(.upload(hash: hash))
        }
        #expect(runner.requests.isEmpty)
    }

    // MARK: - Arguments

    @Test func previewArguments() {
        #expect(HistorySyncService.arguments(for: .preview) ==
            ["run", "--env-file", ".env", "python", "-m", "scripts.sync_orbit", "--dry-run", "--json"])
    }

    @Test func uploadArguments() {
        #expect(HistorySyncService.arguments(for: .upload(hash: "0123456789abcdef")) ==
            ["run", "--env-file", ".env", "python", "-m", "scripts.sync_orbit", "--json", "--yes", "0123456789abcdef"])
    }

    @Test(arguments: [HistorySyncMode.preview, .upload(hash: "0123456789abcdef")])
    func argumentsNeverCarryAllowOrPurgeFlags(mode: HistorySyncMode) {
        let arguments = HistorySyncService.arguments(for: mode)
        #expect(!arguments.contains { $0.hasPrefix("--allow") || $0 == "--purge" })
    }

    // MARK: - Request

    @Test func requestSetsDirectoryExportPathAndPath() throws {
        let request = try service().makeRequest(for: .preview)

        #expect(request.executable.path == Self.brewUv)
        #expect(request.arguments == HistorySyncService.arguments(for: .preview))
        #expect(request.directory.path == "/tmp/agent")
        #expect(request.environment["ORBIT_EXPORT_PATH"] == "/tmp/Export")
        #expect(request.environment["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(request.environment["HOME"] == "/Users/x")
        #expect(request.timeout == .seconds(120))
    }

    @Test func uploadRequestHasTheLongTimeout() throws {
        let request = try service().makeRequest(for: .upload(hash: "0123456789abcdef"))
        #expect(request.timeout == .seconds(600))
    }

    @Test func requestOverridesAnInheritedExportPath() throws {
        let request = try service(baseEnvironment: ["ORBIT_EXPORT_PATH": "/tmp/Other"])
            .makeRequest(for: .preview)
        #expect(request.environment["ORBIT_EXPORT_PATH"] == "/tmp/Export")
    }

    @Test(arguments: [[:], ["PATH": ""]])
    func missingPathFallsBackToTheSystemDirectories(environment: [String: String]) throws {
        let request = try service(baseEnvironment: environment).makeRequest(for: .preview)
        #expect(request.environment["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func uvDirectoryIsNotRepeatedAtTheStartOfPath() throws {
        let request = try service(baseEnvironment: ["PATH": "/opt/homebrew/bin:/usr/bin"])
            .makeRequest(for: .preview)
        #expect(request.environment["PATH"] == "/opt/homebrew/bin:/usr/bin")
    }

    @Test func repoPathIsTrimmedAndItsTildeExpanded() throws {
        let files: Set<String> = ["/Users/x/agent/scripts/sync_orbit.py", "/Users/x/agent/.env"]
        let request = try service(repoPath: "  ~/agent\n", files: files).makeRequest(for: .preview)
        #expect(request.directory.path == "/Users/x/agent")
    }

    @Test func uvCandidatesKeepTheirOrder() {
        #expect(HistorySyncService.uvCandidates ==
            ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", "~/.local/bin/uv", "~/.cargo/bin/uv"])
    }

    @Test func picksTheFirstExecutableUvCandidate() throws {
        let only = try service(executables: ["/Users/x/.local/bin/uv"]).makeRequest(for: .preview)
        #expect(only.executable.path == "/Users/x/.local/bin/uv")

        let both = try service(executables: ["/Users/x/.cargo/bin/uv", "/usr/local/bin/uv"])
            .makeRequest(for: .preview)
        #expect(both.executable.path == "/usr/local/bin/uv")
    }

    // MARK: - Configuration errors

    @Test(arguments: [nil, "   "])
    func throwsNotConfigured(repoPath: String?) async {
        await expectRejected(.notConfigured) { service(runner: $0, repoPath: repoPath) }
    }

    @Test func throwsScriptNotFound() async {
        await expectRejected(.scriptNotFound("/tmp/agent")) {
            service(runner: $0, files: ["/tmp/agent/.env"])
        }
    }

    @Test func throwsEnvFileNotFound() async {
        await expectRejected(.envFileNotFound("/tmp/agent")) {
            service(runner: $0, files: ["/tmp/agent/scripts/sync_orbit.py"])
        }
    }

    @Test func throwsUvNotFound() async {
        await expectRejected(.uvNotFound) { service(runner: $0, executables: []) }
    }

    @Test func uploadRejectsAnEmptyHash() async {
        await expectUploadRejected(hash: "")
    }

    @Test func uploadRejectsAHashThatLooksLikeAFlag() async {
        await expectUploadRejected(hash: "--purge")
    }

    @Test(arguments: ["abc def", "abc\n", "\tabc"])
    func uploadRejectsAHashWithWhitespace(hash: String) async {
        await expectUploadRejected(hash: hash)
    }

    // MARK: - Result

    @Test(arguments: [(Int32(0), false), (Int32(2), true)])
    func interpretSuccess(exitCode: Int32, blocked: Bool) throws {
        let run = try HistorySyncService.interpret(result(exitCode, stdout: json, stderr: "Installed 3 packages"))

        #expect(run.preview == (try HistorySyncPreview.decode(Data(json.utf8))))
        #expect(run.hasBlockedWorkspaces == blocked)
    }

    @Test func interpretExit1CarriesStderrTail() {
        let stderr = String(repeating: "a", count: 1000) + String(repeating: "b", count: 4000)
        #expect(throws: HistorySyncError.scriptFailed(exitCode: 1, message: String(repeating: "b", count: 4000))) {
            try HistorySyncService.interpret(result(1, stderr: stderr + "\n"))
        }
    }

    @Test func interpretOtherExitCodeIsFailure() {
        #expect(throws: HistorySyncError.scriptFailed(exitCode: 127, message: "command not found")) {
            try HistorySyncService.interpret(result(127, stdout: json, stderr: "  command not found\n"))
        }
    }

    @Test func interpretGarbageOutputWithExit0() {
        #expect(throws: HistorySyncError.unexpectedOutput(message: "")) {
            try HistorySyncService.interpret(result(0, stdout: "not json"))
        }
    }

    @Test func interpretExit2WithEmptyStdoutCarriesStderr() {
        #expect(throws: HistorySyncError.unexpectedOutput(message: "error: failed to resolve")) {
            try HistorySyncService.interpret(result(2, stderr: "error: failed to resolve"))
        }
    }

    // MARK: - Run

    @Test func runSendsTheRequestAndReturnsThePreview() async throws {
        let runner = FakeCommandRunner()
        runner.results = [.success(result(2, stdout: json))]
        let service = service(runner: runner)

        let run = try await service.run(.preview)

        #expect(run.hasBlockedWorkspaces)
        #expect(runner.requests == [try service.makeRequest(for: .preview)])
    }

    @Test(arguments: [
        (CommandError.timedOut, HistorySyncError.timedOut),
        (CommandError.couldNotLaunch("x"), HistorySyncError.couldNotLaunch("x")),
    ])
    func runMapsRunnerErrors(thrown: CommandError, expected: HistorySyncError) async {
        let runner = FakeCommandRunner()
        runner.results = [.failure(thrown)]
        let service = service(runner: runner)

        await #expect(throws: expected) { try await service.run(.preview) }
    }

    @Test func runLetsCancellationThrough() async {
        let runner = FakeCommandRunner()
        runner.hangingCalls = [0]
        let service = service(runner: runner)

        let task = Task { try await service.run(.preview) }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: - Messages

    @Test func timeoutMessageNeitherAssumesACauseNorAsksToRetry() {
        #expect(HistorySyncError.timedOut.userMessage == "El script no terminó a tiempo y Orbit lo cortó.")
    }

    @Test func interruptedUploadHasItsOwnMessage() {
        #expect(HistorySyncError.interrupted.userMessage == "La subida se interrumpió antes de terminar.")
    }

    @Test func everyErrorHasASpanishUserMessage() {
        let errors: [HistorySyncError] = [
            .notConfigured, .scriptNotFound("/tmp/agent"), .envFileNotFound("/tmp/agent"), .uvNotFound,
            .couldNotLaunch("x"), .timedOut, .scriptFailed(exitCode: 1, message: ""),
            .unexpectedOutput(message: ""), .interrupted,
        ]
        #expect(errors.allSatisfy { !$0.userMessage.isEmpty })
        #expect(HistorySyncError.notConfigured.userMessage.contains("Ajustes"))
    }

    @Test(arguments: [
        HistorySyncError.scriptFailed(exitCode: 1, message: "boom"),
        .unexpectedOutput(message: "boom"),
    ])
    func userMessageIncludesTheScriptReason(error: HistorySyncError) {
        #expect(error.userMessage.hasSuffix("\n\nboom"))
    }
}
#endif
