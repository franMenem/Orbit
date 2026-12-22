#if os(macOS)
import Foundation
import Testing
@testable import Orbit

/// The runner against real system tools only: `/bin/sh` and `/bin/sleep`.
struct CommandRunnerTests {

    // MARK: - Helpers

    private func shell(
        _ script: String,
        directory: URL = FileManager.default.temporaryDirectory,
        environment: [String: String] = [:],
        timeout: Duration = .seconds(10)
    ) -> CommandRequest {
        CommandRequest(
            executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", script],
            directory: directory,
            environment: environment.merging(["PATH": "/usr/bin:/bin"]) { mine, _ in mine },
            timeout: timeout
        )
    }

    private func sleep(seconds: Int, timeout: Duration) -> CommandRequest {
        CommandRequest(
            executable: URL(filePath: "/bin/sleep"),
            arguments: ["\(seconds)"],
            directory: FileManager.default.temporaryDirectory,
            environment: [:],
            timeout: timeout
        )
    }

    private func run(_ request: CommandRequest) async throws -> CommandResult {
        try await ProcessCommandRunner().run(request)
    }

    // MARK: - Tests

    @Test func capturesExitCodeStdoutAndStderr() async throws {
        let result = try await run(shell("printf out; printf err >&2; exit 2"))

        #expect(result.exitCode == 2)
        #expect(result.stdout == Data("out".utf8))
        #expect(result.stderr == Data("err".utf8))
    }

    @Test func signalDeathIsNotReportedAsAnExitCode() async throws {
        let result = try await run(shell("kill -KILL $$"))

        #expect(result.exitCode == 128 + 9)
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        let result = try await run(shell("head -c 300000 /dev/zero >&2; head -c 300000 /dev/zero"))

        #expect(result.stdout.count == 300_000)
        #expect(result.stderr.count == 300_000)
    }

    @Test func passesDirectoryAndEnvironment() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OrbitRunnerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // `pwd` prints the physical path, and the temporary folder sits behind a symlink.
        let resolved = try #require(realpath(directory.path, nil))
        defer { free(resolved) }

        let result = try await run(shell(
            #"pwd; printf %s "$ORBIT_PROBE""#,
            directory: directory,
            environment: ["ORBIT_PROBE": "x"]
        ))

        #expect(String(decoding: result.stdout, as: UTF8.self) == String(cString: resolved) + "\nx")
    }

    @Test func stdinIsClosed() async throws {
        let result = try await run(shell("cat; echo done"))

        #expect(result.stdout == Data("done\n".utf8))
    }

    @Test func timeoutTerminatesTheProcess() async {
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut) {
            try await run(sleep(seconds: 5, timeout: .milliseconds(200)))
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func cancellationTerminatesTheProcess() async throws {
        let task = Task { try await run(sleep(seconds: 5, timeout: .seconds(10))) }
        try await Task.sleep(for: .milliseconds(200))

        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func alreadyCancelledTaskDoesNotLaunch() async {
        let marker = FileManager.default.temporaryDirectory
            .appending(path: "OrbitRunnerTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let request = shell(": > '\(marker.path)'")

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await run(request)
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func timeoutReturnsEvenIfAGrandchildKeepsThePipeOpen() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appending(path: "OrbitRunnerTests-\(UUID().uuidString)")
        defer {
            // The runner only signals the direct child, so the test reaps the grandchild.
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
        }

        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut) {
            try await run(shell("sleep 30 & echo $! > '\(pidFile.path)'; wait", timeout: .milliseconds(200)))
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func missingExecutableThrowsCouldNotLaunch() async {
        let request = CommandRequest(
            executable: URL(filePath: "/nonexistent/tool"),
            arguments: [],
            directory: FileManager.default.temporaryDirectory,
            environment: [:],
            timeout: .seconds(10)
        )

        await #expect {
            try await run(request)
        } throws: { error in
            guard case CommandError.couldNotLaunch = error else { return false }
            return true
        }
    }

    @Test func fakeReturnsScriptedResultsAndHangsUntilCancelled() async throws {
        let fake = FakeCommandRunner()
        let scripted = CommandResult(exitCode: 0, stdout: Data("ok".utf8), stderr: Data())
        fake.results = [.success(scripted)]
        fake.hangingCalls = [0]
        let request = shell("true")

        let hanging = Task { try await fake.run(request) }
        while fake.requests.isEmpty { await Task.yield() }
        hanging.cancel()

        await #expect(throws: CancellationError.self) { try await hanging.value }
        #expect(try await fake.run(request) == scripted)
        #expect(fake.requests == [request, request])
    }
}
#endif
