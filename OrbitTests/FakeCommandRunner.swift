#if os(macOS)
import Foundation
@testable import Orbit

/// Scripted stand-in for the process runner. Tests never launch a real script.
///
/// Set `results` and `hangingCalls` before the first `run`.
final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    /// Consumed in order, one per call that doesn't hang.
    var results: [Result<CommandResult, CommandError>] = []
    /// Calls (0-based index into `requests`) that don't return until their task is
    /// cancelled, then throw `CancellationError`. They consume no result.
    var hangingCalls: Set<Int> = []

    private let lock = NSLock()
    private var recorded: [CommandRequest] = []

    var requests: [CommandRequest] {
        lock.withLock { recorded }
    }

    func run(_ request: CommandRequest) async throws -> CommandResult {
        let next: Result<CommandResult, CommandError>? = lock.withLock {
            let call = recorded.count
            recorded.append(request)
            if hangingCalls.contains(call) { return nil }
            guard !results.isEmpty else {
                return .failure(.couldNotLaunch("FakeCommandRunner: no scripted result"))
            }
            return results.removeFirst()
        }
        if let next { return try next.get() }

        // Nothing is ever yielded: the loop only ends when the task is cancelled.
        let (stream, continuation) = AsyncStream.makeStream(of: Never.self)
        defer { continuation.finish() }
        for await _ in stream {}
        throw CancellationError()
    }
}
#endif
