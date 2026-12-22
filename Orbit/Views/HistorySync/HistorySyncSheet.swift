#if os(macOS)
import SwiftUI

/// The "Sincronizar historial" window: shows what an upload would change and
/// uploads it on request. Nothing it shows is logged or saved.
struct HistorySyncSheet: View {
    let model: HistorySyncModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: 560)
        // A scroll view reports no height of its own: without an ideal one the
        // sheet would collapse.
        .frame(minHeight: 320, idealHeight: 620, maxHeight: 620)
        .background(Nocturne.surface)
        .interactiveDismissDisabled(!model.canClose)
        .onAppear {
            if case .uploading = model.state { return }
            model.loadPreview()
        }
        // Stops a preview in progress; an upload goes on.
        .onDisappear { model.cancel() }
    }

    /// The preview on screen, which stays there while it is being uploaded.
    private var shownPreview: HistorySyncPreview? {
        switch model.state {
        case .preview(let preview), .uploading(let preview): preview
        case .idle, .loadingPreview, .uploaded, .failed: nil
        }
    }

    private var isUploading: Bool {
        if case .uploading = model.state { true } else { false }
    }

    private var isBusy: Bool {
        switch model.state {
        case .loadingPreview, .uploading: true
        case .idle, .preview, .uploaded, .failed: false
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("Sincronizar historial")
                .font(Nocturne.Font_.inter(15, .semibold))
                .foregroundStyle(Nocturne.text)
            if let preview = shownPreview {
                Text(preview.host)
                    .font(Nocturne.Font_.control)
                    .foregroundStyle(Nocturne.textMuted)
                    .textSelection(.enabled)
                Text(HistorySyncSheetText.latestActivity(preview.snapshotLatest))
                    .font(Nocturne.Font_.meta)
                    .foregroundStyle(Nocturne.textDim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Space.lg)
        .padding(.vertical, DS.Space.md)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Nocturne.border).frame(height: 1)
        }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if let preview = shownPreview {
            scrolling {
                HistorySyncPreviewContent(preview: preview)
                    .disabled(isUploading)
                    .opacity(isUploading ? 0.5 : 1)
            }
        } else {
            switch model.state {
            case .uploaded(let run):
                scrolling { uploaded(run) }
            case .failed(let error, let duringUpload):
                scrolling { failure(error, duringUpload: duringUpload) }
            case .idle, .loadingPreview, .preview, .uploading:
                progress("Calculando la vista previa…")
            }
        }
    }

    private func scrolling(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Space.lg)
        }
    }

    private func progress(_ label: String) -> some View {
        HStack(spacing: DS.Space.sm) {
            ProgressView()
                .controlSize(.small)
            Text(label)
                .font(Nocturne.Font_.control)
                .foregroundStyle(Nocturne.textDim)
        }
    }

    private func uploaded(_ run: HistorySyncRun) -> some View {
        let blocked = HistorySyncSheetText.blockedNames(in: run)
        return VStack(alignment: .leading, spacing: DS.Space.md) {
            Text(HistorySyncSheetText.uploadedTitle(host: run.preview.host))
                .font(Nocturne.Font_.rowTitle)
                .foregroundStyle(Nocturne.text)
            Text(HistorySyncSheetText.uploadedCounts(run.preview.totals))
                .font(Nocturne.Font_.control)
                .foregroundStyle(Nocturne.textMuted)
            if !blocked.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(HistorySyncSheetText.blockedMark)
                        .font(Nocturne.Font_.control)
                        .foregroundStyle(Nocturne.textMuted)
                    ForEach(Array(blocked.enumerated()), id: \.offset) { _, name in
                        Text(name)
                            .font(Nocturne.Font_.body)
                            .foregroundStyle(Nocturne.text)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func failure(_ error: HistorySyncError, duringUpload: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            if duringUpload {
                Text(HistorySyncModel.uploadFailureText)
                    .font(Nocturne.Font_.rowTitle)
                    .foregroundStyle(Nocturne.text)
            }
            Text(error.userMessage)
                .font(Nocturne.Font_.body)
                .foregroundStyle(Nocturne.textMuted)
        }
        .textSelection(.enabled)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: DS.Space.sm) {
            Button("Cerrar") { dismiss() }
                .buttonStyle(OutlineNeutralButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(!model.canClose)
                .opacity(model.canClose ? 1 : 0.4)
            if isUploading {
                progress("Subiendo…")
                    .padding(.leading, DS.Space.sm)
            }
            Spacer()
            Button("Vista previa de nuevo") { model.loadPreview() }
                .buttonStyle(OutlineNeutralButtonStyle())
                .disabled(isBusy)
                .opacity(isBusy ? 0.4 : 1)
            // No keyboard shortcut: a stray Return must never upload.
            Button("Subir") { model.upload() }
                .buttonStyle(OutlineAccentButtonStyle())
                .disabled(!model.canUpload)
                .opacity(model.canUpload ? 1 : 0.4)
        }
        .padding(DS.Space.lg)
        .overlay(alignment: .top) {
            Rectangle().fill(Nocturne.border).frame(height: 1)
        }
    }
}

// MARK: - Preview content

/// Rows have no stable id, so every list here is iterated by index.
private struct HistorySyncPreviewContent: View {
    let preview: HistorySyncPreview

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.lg) {
            if let notice = HistorySyncSheetText.pendingInboxNotice(preview.pendingInbox) {
                HistorySyncWarning(text: notice)
            }
            ForEach(Array(preview.warnings.enumerated()), id: \.offset) { _, warning in
                HistorySyncWarning(text: warning)
            }
            ForEach(Array(preview.workspaces.enumerated()), id: \.offset) { _, workspace in
                HistorySyncWorkspaceSection(workspace: workspace)
            }
        }
    }
}

private struct HistorySyncWarning: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
            Text(text)
                .font(Nocturne.Font_.control)
                .textSelection(.enabled)
        }
        .foregroundStyle(Nocturne.textMuted)
    }
}

/// Not `SectionCaps`: these headings are shown as written, without uppercasing.
private struct HistorySyncHeading: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Nocturne.Font_.inter(11, .semibold))
            .foregroundStyle(Nocturne.textDim)
    }
}

private struct HistorySyncWorkspaceSection: View {
    let workspace: HistorySyncPreview.Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(workspace.workspace)
                    .font(Nocturne.Font_.rowTitle)
                    .foregroundStyle(Nocturne.text)
                Text(HistorySyncSheetText.lastCopy(workspace.lastSyncedAt))
                    .font(Nocturne.Font_.meta)
                    .foregroundStyle(Nocturne.textDim)
                Text(HistorySyncSheetText.counts(workspace.counts))
                    .font(Nocturne.Font_.meta)
                    .foregroundStyle(Nocturne.textDim)
            }

            if workspace.blocked {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HistorySyncWarning(text: HistorySyncSheetText.blockedMark)
                    ForEach(Array(workspace.reasons.enumerated()), id: \.offset) { _, reason in
                        Text(reason)
                            .font(Nocturne.Font_.control)
                            .foregroundStyle(Nocturne.textMuted)
                            .textSelection(.enabled)
                    }
                }
            }

            ForEach(Array(workspace.warnings.enumerated()), id: \.offset) { _, warning in
                HistorySyncWarning(text: warning)
            }

            ForEach(HistorySyncSheetText.groups(of: workspace), id: \.kind) { group in
                if group.kind.isCollapsible {
                    DisclosureGroup {
                        rows(group)
                            .padding(.top, DS.Space.sm)
                    } label: {
                        HistorySyncHeading(text: group.kind.title)
                    }
                } else {
                    VStack(alignment: .leading, spacing: DS.Space.sm) {
                        HistorySyncHeading(text: group.kind.title)
                        rows(group)
                    }
                }
            }

            if !workspace.sensitive.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.sm) {
                    HistorySyncHeading(text: "Datos sensibles")
                    ForEach(Array(workspace.sensitive.enumerated()), id: \.offset) { _, hit in
                        Text(HistorySyncSheetText.sensitive(hit))
                            .font(Nocturne.Font_.control)
                            .foregroundStyle(Nocturne.textMuted)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.md)
        .nocturneElevation(.card)
    }

    private func rows(_ group: HistorySyncSheetText.Group) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.sm) {
                        Text(row.title)
                            .font(Nocturne.Font_.body)
                            .foregroundStyle(Nocturne.text)
                        Spacer(minLength: DS.Space.sm)
                        Text(row.status)
                            .font(Nocturne.Font_.chip)
                            .foregroundStyle(Nocturne.textDim)
                    }
                    if group.kind.showsNotes, let note = row.clientNote {
                        Text(note)
                            .font(Nocturne.Font_.control)
                            .foregroundStyle(Nocturne.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
