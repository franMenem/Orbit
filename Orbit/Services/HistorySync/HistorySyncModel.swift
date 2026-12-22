#if os(macOS)
import Foundation
import Observation

/// The states of the history sync window. It owns the task that runs the script,
/// so an upload goes on even if the view that started it goes away.
@Observable final class HistorySyncModel {
    enum State: Equatable {
        case idle
        case loadingPreview
        case preview(HistorySyncPreview)
        case uploading(HistorySyncPreview)
        case uploaded(HistorySyncRun)
        case failed(HistorySyncError, duringUpload: Bool)
    }

    /// An upload that fails may have written before failing.
    static let uploadFailureText = "La subida no terminó bien. Puede haberse escrito una parte. "
        + "Corré la vista previa de nuevo para ver qué quedó."

    private(set) var state: State = .idle

    /// The last run started. Readable so tests can wait for one that was replaced.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    /// Identifies the run whose result counts: a cancelled one can still finish later.
    @ObservationIgnored private var currentRun = 0
    private let service: HistorySyncService
    private let refreshOrbit: () -> Void

    init(service: HistorySyncService, refreshOrbit: @escaping () -> Void) {
        self.service = service
        self.refreshOrbit = refreshOrbit
    }

    var canUpload: Bool {
        if case .preview(let preview) = state { preview.canUpload } else { false }
    }

    var canClose: Bool {
        if case .uploading = state { false } else { true }
    }

    func loadPreview() {
        switch state {
        case .loadingPreview, .uploading: return
        case .idle, .preview, .uploaded, .failed: break
        }
        state = .loadingPreview
        refreshOrbit()
        start(.preview, duringUpload: false) { .preview($0.preview) }
    }

    /// Uploads exactly what the shown preview reported, identified by its hash.
    func upload() {
        guard case .preview(let preview) = state, preview.canUpload else { return }
        state = .uploading(preview)
        start(.upload(hash: preview.hash), duringUpload: true) { .uploaded($0) }
    }

    /// Cancels a preview in progress. An upload is never cancelled: it could stop
    /// halfway through a write.
    func cancel() {
        guard case .loadingPreview = state else { return }
        currentRun += 1
        task?.cancel()
        state = .idle
    }

    /// Returns once the last run started has finished. For tests.
    func waitUntilSettled() async {
        await task?.value
    }

    private func start(
        _ mode: HistorySyncMode,
        duringUpload: Bool,
        onSuccess: @escaping (HistorySyncRun) -> State
    ) {
        currentRun += 1
        let run = currentRun
        task = Task {
            let outcome: State
            do {
                outcome = onSuccess(try await service.run(mode))
            } catch is CancellationError {
                outcome = .idle
            } catch {
                let failure = error as? HistorySyncError ?? .couldNotLaunch(String(describing: error))
                outcome = .failed(failure, duringUpload: duringUpload)
            }
            guard run == currentRun else { return }
            state = outcome
        }
    }
}
#endif
