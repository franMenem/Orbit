#if os(macOS)
import Foundation

nonisolated struct CommandRequest: Equatable, Sendable {
    let executable: URL
    let arguments: [String]
    let directory: URL
    /// The whole environment of the child: nothing is inherited.
    let environment: [String: String]
    let timeout: Duration
}

nonisolated struct CommandResult: Equatable, Sendable {
    /// A process killed by a signal reports 128 + the signal, as a shell does,
    /// so it can't be mistaken for an exit code of its own.
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

nonisolated enum CommandError: Error, Equatable {
    case couldNotLaunch(String)
    case timedOut
}

nonisolated protocol CommandRunning: Sendable {
    /// Throws `CommandError`, or `CancellationError` if the calling task is cancelled.
    ///
    /// After `CommandError.timedOut` or `CancellationError` the child, or its
    /// descendants, may still be running: only SIGTERM is sent to the direct child,
    /// and the call returns without waiting for it to exit. Callers must not assume
    /// the command had no effect.
    func run(_ request: CommandRequest) async throws -> CommandResult
}

nonisolated struct ProcessCommandRunner: CommandRunning {
    init() {}

    func run(_ request: CommandRequest) async throws -> CommandResult {
        let execution = CommandExecution(request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { execution.start($0) }
        } onCancel: {
            execution.cancel()
        }
    }
}

/// One child process from launch to result. It drains both pipes while the
/// process runs, so a full pipe buffer never blocks the child.
///
/// Every mutable property is confined to `queue`, which also delivers the pipe,
/// timer and termination events.
private nonisolated final class CommandExecution: @unchecked Sendable {
    private let request: CommandRequest
    private let queue = DispatchQueue(label: "Orbit.CommandExecution")
    private let process = Process()

    /// Non-nil from launch until the result is delivered.
    private var continuation: CheckedContinuation<CommandResult, any Error>?
    private var isCancelled = false
    private var openPipes: [DispatchSourceRead] = []
    private var timer: DispatchSourceTimer?
    private var stdout = Data()
    private var stderr = Data()
    private var exitCode: Int32?

    init(_ request: CommandRequest) {
        self.request = request
    }

    func start(_ continuation: CheckedContinuation<CommandResult, any Error>) {
        queue.async { self.launch(continuation) }
    }

    func cancel() {
        queue.async {
            self.isCancelled = true
            self.stop(throwing: CancellationError())
        }
    }

    private func launch(_ continuation: CheckedContinuation<CommandResult, any Error>) {
        guard !isCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.executableURL = request.executable
        process.arguments = request.arguments
        process.currentDirectoryURL = request.directory
        process.environment = request.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            let code = process.terminationReason == .uncaughtSignal ? 128 + status : status
            self?.queue.async {
                self?.childExited(with: code)
            }
        }

        do {
            try process.run()
        } catch {
            continuation.resume(throwing: CommandError.couldNotLaunch(error.localizedDescription))
            return
        }

        self.continuation = continuation
        openPipes = [
            drain(outPipe.fileHandleForReading, into: \.stdout),
            drain(errPipe.fileHandleForReading, into: \.stderr),
        ]

        startTimer(after: request.timeout) {
            // A child that has already exited did not time out, even if the
            // news of its exit is still on the way.
            guard self.process.isRunning else { return }
            self.stop(throwing: CommandError.timedOut)
        }
    }

    /// Replaces the pending timer, if any.
    private func startTimer(after delay: Duration, handler: @escaping () -> Void) {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + delay / .seconds(1))
        timer.setEventHandler(handler: handler)
        timer.activate()
        self.timer = timer
    }

    /// The timeout no longer applies. End of file normally follows at once, but a
    /// grandchild can hold a pipe open: wait a little, then keep what was read.
    private func childExited(with code: Int32) {
        guard continuation != nil else { return }
        exitCode = code
        startTimer(after: .seconds(2)) { self.deliver(exitCode: code) }
        finishIfComplete()
    }

    /// Appends what arrives on `handle` until end of file. One read per event, so
    /// a child that never stops writing can't starve the timer or a cancellation.
    private func drain(
        _ handle: FileHandle,
        into output: ReferenceWritableKeyPath<CommandExecution, Data>
    ) -> DispatchSourceRead {
        let descriptor = handle.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [unowned source] in
            // An event already queued when the source was cancelled must not read.
            guard !source.isCancelled else { return }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                self[keyPath: output].append(contentsOf: buffer[..<count])
            } else if count == 0 || errno != EINTR {
                // A failed read is deliberately treated as end of file: the call
                // still reports the exit code, with whatever was read until then.
                source.cancel()
                self.openPipes.removeAll { $0 === source }
                self.finishIfComplete()
            }
        }
        // The descriptor may only be closed once the source has let go of it.
        source.setCancelHandler { try? handle.close() }
        source.activate()
        return source
    }

    private func finishIfComplete() {
        guard openPipes.isEmpty, let exitCode else { return }
        deliver(exitCode: exitCode)
    }

    private func deliver(exitCode: Int32) {
        finish(.success(CommandResult(exitCode: exitCode, stdout: stdout, stderr: stderr)))
    }

    /// Terminates the process and delivers `error` at once. It doesn't wait for
    /// end of file: `terminate()` only signals the direct child, and a surviving
    /// grandchild keeps the pipes open.
    private func stop(throwing error: any Error) {
        guard continuation != nil else { return }
        if process.isRunning { process.terminate() }
        finish(.failure(error))
    }

    private func finish(_ result: Result<CommandResult, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        // Cancelling also releases the handlers, which retain `self`.
        timer?.cancel()
        timer = nil
        openPipes.forEach { $0.cancel() }
        openPipes = []
        continuation.resume(with: result)
    }
}
#endif
