#if os(macOS)
import Foundation
import Testing
@testable import Orbit

/// The presentation decisions of the history sync window, checked without it.
@MainActor
struct HistorySyncSheetTextTests {

    private func workspaces() throws -> [HistorySyncPreview.Workspace] {
        try HistorySyncPreview.decode(Data(HistorySyncPreviewFixtures.preview().utf8)).workspaces
    }

    @Test func pendingInboxNoticeSaysHowManyFiles() {
        #expect(HistorySyncSheetText.pendingInboxNotice(0) == nil)
        #expect(HistorySyncSheetText.pendingInboxNotice(3) ==
            "El Inbox de Orbit tiene 3 archivo(s) sin importar o fallidos (revisá Inbox/Failed). "
            + "No se puede subir.")
    }

    @Test func aWorkspaceNeverCopiedSaysNunca() {
        #expect(HistorySyncSheetText.lastCopy(nil) == "Última copia: nunca")

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(HistorySyncSheetText.lastCopy(date) ==
            "Última copia: \(date.formatted(date: .numeric, time: .shortened))")
    }

    @Test func countsLineNamesTheFourCounts() {
        let counts = HistorySyncPreview.Counts(insert: 1, update: 2, delete: 3, unchanged: 4)

        #expect(HistorySyncSheetText.counts(counts) == "Se agregan 1 · Cambian 2 · Se borran 3 · Sin cambios 4")
    }

    @Test func uploadedCountsLineIsInThePastTense() {
        let counts = HistorySyncPreview.Counts(insert: 1, update: 2, delete: 3, unchanged: 4)

        #expect(HistorySyncSheetText.uploadedCounts(counts) ==
            "Agregadas 1 · Cambiadas 2 · Borradas 3 · Sin cambios 4")
        // The preview is shown before anything is uploaded, so it stays in the present.
        #expect(HistorySyncSheetText.counts(counts) == "Se agregan 1 · Cambian 2 · Se borran 3 · Sin cambios 4")
    }

    @Test func emptyGroupsAreNotShown() throws {
        let workspaces = try workspaces()

        let all = HistorySyncSheetText.groups(of: workspaces[0])
        #expect(all.map(\.kind) == [.inserts, .updates, .deletes, .noNote])
        #expect(all.map(\.rows.count) == [1, 1, 1, 2])
        #expect(HistorySyncSheetText.groups(of: workspaces[1]).isEmpty)
    }

    @Test func groupTitlesAndNotes() {
        #expect(HistorySyncSheetText.GroupKind.allCases.map(\.title) ==
            ["Se agregan", "Cambian", "Se borran", "No copiadas: sin nota [client]"])
        // Only what gets copied shows its note; only the uncopied ones start collapsed.
        #expect(HistorySyncSheetText.GroupKind.allCases.map(\.showsNotes) == [true, true, false, false])
        #expect(HistorySyncSheetText.GroupKind.allCases.map(\.isCollapsible) == [false, false, false, true])
    }

    @Test func sensitiveHitSaysWhetherItWasCopied() throws {
        let hit = try #require(try workspaces()[0].sensitive.first)

        #expect(HistorySyncSheetText.sensitive(hit) == "Rover ROV-1 · client_note · email · afuera")
        #expect(HistorySyncSheetText.sensitiveStatus(allowed: true) == "copiada")
        #expect(HistorySyncSheetText.sensitiveStatus(allowed: false) == "afuera")
    }

    @Test func uploadedSummaryNamesTheHostAndTheBlockedWorkspaces() throws {
        let preview = try HistorySyncPreview.decode(Data(HistorySyncPreviewFixtures.preview().utf8))

        #expect(HistorySyncSheetText.uploadedTitle(host: preview.host) == "Subido a example-host.neon.tech")
        #expect(HistorySyncSheetText.blockedNames(in: HistorySyncRun(preview: preview,
                                                                     hasBlockedWorkspaces: true)) == ["Globex"])
        #expect(HistorySyncSheetText.blockedNames(in: HistorySyncRun(preview: preview,
                                                                     hasBlockedWorkspaces: false)).isEmpty)
    }
}
#endif
