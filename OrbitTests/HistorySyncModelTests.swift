#if os(macOS)
import Foundation
import Testing
@testable import Orbit

/// The states of the history sync window. The service is real and the runner is
/// a fake: nothing is launched or read.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HistorySyncModelTests {

    // MARK: - Helpers

    private static let hash = "0123456789abcdef"

    private func makeModel(runner: any CommandRunning,
                           refreshOrbit: @escaping () -> Void = {}) -> HistorySyncModel {
        let service = HistorySyncService(runner: runner,
                                         repoPath: { "/tmp/agent" },
                                         exportFolder: URL(filePath: "/tmp/Export", directoryHint: .isDirectory),
                                         fileExists: { _ in true },
                                         isExecutable: { _ in true })
        return HistorySyncModel(service: service, refreshOrbit: refreshOrbit)
    }

    private func success(_ exitCode: Int32 = 0, pendingInbox: Int = 0) -> Result<CommandResult, CommandError> {
        let json = HistorySyncPreviewFixtures.preview(pendingInbox: pendingInbox)
        return .success(CommandResult(exitCode: exitCode, stdout: Data(json.utf8), stderr: Data()))
    }

    private var scriptError: Result<CommandResult, CommandError> {
        .success(CommandResult(exitCode: 1, stdout: Data(), stderr: Data("boom".utf8)))
    }

    private func preview(pendingInbox: Int = 0) throws -> HistorySyncPreview {
        try HistorySyncPreview.decode(Data(HistorySyncPreviewFixtures.preview(pendingInbox: pendingInbox).utf8))
    }

    /// A model that already shows a preview, followed by the given results.
    private func modelShowingAPreview(
        then results: [Result<CommandResult, CommandError>],
        refreshOrbit: @escaping () -> Void = {}
    ) async -> (HistorySyncModel, FakeCommandRunner) {
        let runner = FakeCommandRunner()
        runner.results = [success()] + results
        let model = makeModel(runner: runner, refreshOrbit: refreshOrbit)
        model.loadPreview()
        await model.waitUntilSettled()
        return (model, runner)
    }

    /// Lets the model's task run until it has reached the runner `count` times.
    private func waitForRequests(_ count: Int, on runner: FakeCommandRunner) async {
        while runner.requests.count < count { await Task.yield() }
    }

    // MARK: - Preview

    @Test func startsIdle() {
        let model = makeModel(runner: FakeCommandRunner())
        #expect(model.state == .idle)
        #expect(!model.canUpload)
        #expect(model.canClose)
    }

    @Test func loadPreviewRefreshesOrbitFirst() async {
        let runner = FakeCommandRunner()
        runner.results = [success()]
        var requestsAtRefresh: [Int] = []
        let model = makeModel(runner: runner) { requestsAtRefresh.append(runner.requests.count) }

        model.loadPreview()
        #expect(model.state == .loadingPreview)
        await model.waitUntilSettled()

        #expect(requestsAtRefresh == [0])
        #expect(runner.requests.count == 1)
    }

    @Test func loadPreviewEndsInPreview() async throws {
        let (model, runner) = await modelShowingAPreview(then: [])

        #expect(model.state == .preview(try preview()))
        #expect(model.canUpload)
        #expect(runner.requests.first?.arguments == HistorySyncService.arguments(for: .preview))
    }

    @Test func previewWithPendingInboxCannotUpload() async throws {
        let runner = FakeCommandRunner()
        runner.results = [success(pendingInbox: 1)]
        let model = makeModel(runner: runner)

        model.loadPreview()
        await model.waitUntilSettled()

        #expect(model.state == .preview(try preview(pendingInbox: 1)))
        #expect(!model.canUpload)
    }

    @Test func failedPreviewCanBeRetried() async throws {
        let runner = FakeCommandRunner()
        runner.results = [scriptError, success()]
        let model = makeModel(runner: runner)

        model.loadPreview()
        await model.waitUntilSettled()
        #expect(model.state == .failed(.scriptFailed(exitCode: 1, message: "boom"), duringUpload: false))

        model.loadPreview()
        await model.waitUntilSettled()
        #expect(model.state == .preview(try preview()))
    }

    @Test func aShownPreviewCanBeLoadedAgain() async {
        var refreshes = 0
        let (model, runner) = await modelShowingAPreview(then: [success()]) { refreshes += 1 }

        model.loadPreview()
        #expect(model.state == .loadingPreview)
        await model.waitUntilSettled()

        #expect(runner.requests.count == 2)
        #expect(refreshes == 2)
    }

    @Test func aNewPreviewCanBeLoadedAfterAnUpload() async throws {
        let (model, _) = await modelShowingAPreview(then: [success(), success()])
        model.upload()
        await model.waitUntilSettled()

        model.loadPreview()
        await model.waitUntilSettled()

        #expect(model.state == .preview(try preview()))
    }

    @Test func secondLoadPreviewWhileLoadingIsIgnored() async throws {
        let runner = FakeCommandRunner()
        runner.results = [success(), success()]
        var refreshes = 0
        let model = makeModel(runner: runner) { refreshes += 1 }

        model.loadPreview()
        model.loadPreview()
        await model.waitUntilSettled()

        #expect(runner.requests.count == 1)
        #expect(refreshes == 1)
        #expect(model.state == .preview(try preview()))
    }

    @Test func unexpectedErrorEndsInCouldNotLaunch() async {
        let model = makeModel(runner: ThrowingRunner())

        model.loadPreview()
        await model.waitUntilSettled()

        #expect(model.state == .failed(.couldNotLaunch("Unexpected()"), duringUpload: false))
    }

    // MARK: - Cancel

    @Test func cancelDuringPreviewEndsIdle() async {
        let runner = FakeCommandRunner()
        runner.hangingCalls = [0]
        let model = makeModel(runner: runner)

        model.loadPreview()
        await waitForRequests(1, on: runner)
        model.cancel()
        #expect(model.state == .idle)
        await model.waitUntilSettled()

        #expect(model.state == .idle)
    }

    @Test func cancellationFromTheRunnerNeverShowsAFailure() async {
        let runner = FakeCommandRunner()
        runner.hangingCalls = [0]
        let model = makeModel(runner: runner)

        model.loadPreview()
        await waitForRequests(1, on: runner)
        // The task is cancelled without going through `cancel()`.
        model.task?.cancel()
        await model.waitUntilSettled()

        #expect(model.state == .idle)
    }

    @Test func lateResultOfACancelledPreviewIsIgnored() async {
        let runner = FakeCommandRunner()
        runner.results = [success()]
        let model = makeModel(runner: runner)

        // The fake still answers a cancelled call that doesn't hang.
        model.loadPreview()
        model.cancel()
        await model.waitUntilSettled()

        #expect(model.state == .idle)
    }

    @Test func staleCancelledRunDoesNotOverwriteANewerPreview() async {
        let runner = FakeCommandRunner()
        runner.hangingCalls = [0, 1]
        let model = makeModel(runner: runner)

        model.loadPreview()
        await waitForRequests(1, on: runner)
        let stale = model.task
        model.cancel()
        model.loadPreview()
        await waitForRequests(2, on: runner)
        await stale?.value

        #expect(model.state == .loadingPreview)
        // Through the task, so a failing expectation above can't leave the run hanging.
        model.task?.cancel()
        await model.waitUntilSettled()
    }

    @Test func cancelOutsideALoadingPreviewKeepsTheState() async throws {
        let (model, _) = await modelShowingAPreview(then: [])

        model.cancel()

        #expect(model.state == .preview(try preview()))
    }

    @Test func cancelDuringUploadDoesNothing() async throws {
        let (model, _) = await modelShowingAPreview(then: [success()])

        model.upload()
        model.cancel()

        #expect(model.state == .uploading(try preview()))
        #expect(model.task?.isCancelled == false)
        await model.waitUntilSettled()
        #expect(model.state == .uploaded(HistorySyncRun(preview: try preview(), hasBlockedWorkspaces: false)))
    }

    // MARK: - Upload

    @Test func uploadSendsTheHashOfTheShownPreview() async {
        let (model, runner) = await modelShowingAPreview(then: [success()])

        model.upload()
        await model.waitUntilSettled()

        #expect(runner.requests.count == 2)
        #expect(Array(runner.requests.last?.arguments.suffix(3) ?? []) == ["--json", "--yes", Self.hash])
    }

    @Test func uploadDoesNotRefreshOrbit() async {
        var refreshes = 0
        let (model, _) = await modelShowingAPreview(then: [success()]) { refreshes += 1 }

        model.upload()
        await model.waitUntilSettled()

        #expect(refreshes == 1)
    }

    @Test(arguments: [(Int32(0), false), (Int32(2), true)])
    func uploadEndsInUploaded(exitCode: Int32, blocked: Bool) async throws {
        let (model, _) = await modelShowingAPreview(then: [success(exitCode)])

        model.upload()
        await model.waitUntilSettled()

        #expect(model.state == .uploaded(HistorySyncRun(preview: try preview(), hasBlockedWorkspaces: blocked)))
        #expect(!model.canUpload)
    }

    @Test func uploadExit1EndsInFailedDuringUpload() async {
        let (model, _) = await modelShowingAPreview(then: [scriptError])

        model.upload()
        await model.waitUntilSettled()

        #expect(model.state == .failed(.scriptFailed(exitCode: 1, message: "boom"), duringUpload: true))
    }

    @Test func uploadTimeoutEndsInFailedDuringUpload() async {
        let (model, _) = await modelShowingAPreview(then: [.failure(.timedOut)])

        model.upload()
        await model.waitUntilSettled()

        #expect(model.state == .failed(.timedOut, duringUpload: true))
    }

    @Test func uploadIsIgnoredOutsidePreview() async {
        let runner = FakeCommandRunner()
        runner.results = [scriptError, success(), success()]
        let model = makeModel(runner: runner)

        model.upload()
        await model.waitUntilSettled()
        #expect(model.state == .idle)
        #expect(runner.requests.isEmpty)

        model.loadPreview()
        model.upload()
        await model.waitUntilSettled()
        model.upload()
        await model.waitUntilSettled()
        #expect(runner.requests.count == 1)

        model.loadPreview()
        await model.waitUntilSettled()
        model.upload()
        model.upload()
        await model.waitUntilSettled()
        model.upload()
        await model.waitUntilSettled()
        #expect(runner.requests.count == 3)
    }

    @Test func uploadIsIgnoredWhenCanUploadIsFalse() async throws {
        let runner = FakeCommandRunner()
        runner.results = [success(pendingInbox: 1)]
        let model = makeModel(runner: runner)
        model.loadPreview()
        await model.waitUntilSettled()

        model.upload()
        await model.waitUntilSettled()

        #expect(model.state == .preview(try preview(pendingInbox: 1)))
        #expect(runner.requests.count == 1)
    }

    @Test func loadPreviewIsIgnoredWhileUploading() async throws {
        var refreshes = 0
        let (model, runner) = await modelShowingAPreview(then: [success()]) { refreshes += 1 }

        model.upload()
        model.loadPreview()

        #expect(model.state == .uploading(try preview()))
        await model.waitUntilSettled()
        #expect(runner.requests.count == 2)
        #expect(refreshes == 1)
    }

    @Test func cancellationDuringUploadEndsInFailedDuringUpload() async {
        let runner = FakeCommandRunner()
        runner.results = [success()]
        runner.hangingCalls = [1]
        let model = makeModel(runner: runner)
        model.loadPreview()
        await model.waitUntilSettled()

        model.upload()
        await waitForRequests(2, on: runner)
        // Nothing in the app does this; the upload may have written before stopping.
        model.task?.cancel()
        await model.waitUntilSettled()

        #expect(model.state == .failed(.interrupted, duringUpload: true))
    }

    // MARK: - Window

    @Test func canCloseIsFalseOnlyWhileUploading() async {
        let runner = FakeCommandRunner()
        runner.results = [success(), scriptError]
        let model = makeModel(runner: runner)
        #expect(model.canClose)

        model.loadPreview()
        #expect(model.canClose)
        await model.waitUntilSettled()
        #expect(model.canClose)

        model.upload()
        #expect(!model.canClose)
        #expect(!model.canUpload)
        await model.waitUntilSettled()
        #expect(model.canClose)
    }

    @Test func terminationIsBlockedExactlyWhileUploading() async {
        let runner = FakeCommandRunner()
        runner.results = [success(), scriptError]
        let model = makeModel(runner: runner)
        #expect(!model.blocksTermination)

        model.loadPreview()
        #expect(!model.blocksTermination)
        await model.waitUntilSettled()
        #expect(!model.blocksTermination)

        model.upload()
        #expect(model.blocksTermination)
        await model.waitUntilSettled()
        #expect(!model.blocksTermination)
    }

    /// Tests never build `shared`, and asking must not build it either.
    @Test func quittingIsNotBlockedWithoutTheSharedModel() {
        #expect(!HistorySyncModel.blocksTermination)
    }

    @Test func uploadFailureTextNeverClaimsNothingWasWritten() {
        #expect(HistorySyncModel.uploadFailureText ==
            "La subida no terminó bien. Puede haberse escrito una parte. "
            + "Corré la vista previa de nuevo para ver qué quedó.")
    }
}

/// A runner that fails with an error the service does not know about.
private nonisolated struct ThrowingRunner: CommandRunning {
    struct Unexpected: Error {}

    func run(_ request: CommandRequest) async throws -> CommandResult {
        throw Unexpected()
    }
}
#endif
