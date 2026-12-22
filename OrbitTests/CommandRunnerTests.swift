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

    private func run(_ request: CommandRequest) async throws -> CommandResult {
        try await ProcessCommandRunner().run(request)
    }

    /// A folder of the test's own, for the pid files the scripts write.
    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OrbitRunnerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The pid a script wrote to `file`, once the whole line is there.
    private func pid(in file: URL) -> pid_t? {
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.hasSuffix("\n") else { return nil }
        return pid_t(text.dropLast())
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    /// Cleans up a process the runner is expected to leave behind, or one it failed to stop.
    private func killLeftover(pidFile: URL) {
        if let pid = pid(in: pidFile) { kill(pid, SIGKILL) }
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
        let directory = try makeTemporaryDirectory()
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

    @Test func timeoutTerminatesTheProcess() async throws {
        let directory = try makeTemporaryDirectory()
        let pidFile = directory.appending(path: "pid")
        defer {
            killLeftover(pidFile: pidFile)
            try? FileManager.default.removeItem(at: directory)
        }

        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut) {
            try await run(shell("echo $$ > '\(pidFile.path)'; exec sleep 5", timeout: .seconds(1)))
        }
        #expect(ContinuousClock.now - start < .seconds(3))

        let child = try #require(pid(in: pidFile))
        #expect(await eventually { isGone(child) })
    }

    @Test func cancellationTerminatesTheProcess() async throws {
        let directory = try makeTemporaryDirectory()
        let pidFile = directory.appending(path: "pid")
        defer {
            killLeftover(pidFile: pidFile)
            try? FileManager.default.removeItem(at: directory)
        }
        let request = shell("echo $$ > '\(pidFile.path)'; exec sleep 5")

        let task = Task { try await run(request) }
        // Not before the child is up, or the cancel could land before the launch.
        try #require(await eventually { pid(in: pidFile) != nil })
        let child = try #require(pid(in: pidFile))

        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await eventually { isGone(child) })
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
        let directory = try makeTemporaryDirectory()
        let pidFile = directory.appending(path: "pid")
        defer {
            // The runner only signals the direct child, so the test reaps the grandchild.
            killLeftover(pidFile: pidFile)
            try? FileManager.default.removeItem(at: directory)
        }

        let start = ContinuousClock.now
        let outcome = await Task {
            try await run(shell("sleep 30 & echo $! > '\(pidFile.path)'; wait", timeout: .seconds(1)))
        }.result
        let elapsed = ContinuousClock.now - start

        // Without a grandchild there is nothing to judge.
        _ = try #require(pid(in: pidFile))
        #expect(throws: CommandError.timedOut) { try outcome.get() }
        #expect(elapsed < .seconds(3))
    }

    @Test func exitedChildKeepsItsResultWhenAGrandchildHoldsThePipe() async throws {
        let directory = try makeTemporaryDirectory()
        let pidFile = directory.appending(path: "pid")
        defer {
            killLeftover(pidFile: pidFile)
            try? FileManager.default.removeItem(at: directory)
        }

        let start = ContinuousClock.now
        let result = try await run(shell("printf out; (sleep 30 & echo $! > '\(pidFile.path)'); exit 3"))
        let elapsed = ContinuousClock.now - start

        _ = try #require(pid(in: pidFile))
        #expect(result.exitCode == 3)
        #expect(result.stdout == Data("out".utf8))
        #expect(elapsed < .seconds(5))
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
