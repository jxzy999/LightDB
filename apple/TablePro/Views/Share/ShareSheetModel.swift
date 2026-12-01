//
//  ShareSheetModel.swift
//  TablePro
//

import AppKit
import Combine
import Foundation

@MainActor
internal final class ShareSheetModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case form
        case created(URL)
    }

    static let previewRowCount = 5

    let request: ShareRequest

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var source: ShareResultSource?
    @Published private(set) var snapshot: ShareSnapshotOutcome?
    @Published private(set) var isCreating = false
    @Published private(set) var failureMessage: String?
    @Published private(set) var sqlSecretKinds: [SecretKind] = []
    @Published private(set) var sqlPersonalData: [SensitiveValueKind] = []
    @Published private(set) var columns: [ShareColumnChoice] = []
    // The loader found the result gone, as when its tab closed or shows another result.
    @Published private(set) var isResultGone = false
    // The rows were masked again since the snapshot was built, and are being read again.
    @Published private(set) var isSourceStale = false

    @Published var title: String
    @Published var note = ""
    @Published var expiry: ShareExpiry = .never
    @Published var hidesSQL = false
    @Published var password = ""
    private let destination: @MainActor (String) async -> URL?
    private let writer: @Sendable (ShareDraft, URL) async throws -> Void
    private var sourceObservation: AnyCancellable?
    private var sourceMaxRows: Int?
    // The row limit of the latest read asked for, done or still in flight, while a reload is in flight.
    private var requestedMaxRows: Int?
    // Moves on every read of the rows, so a read another one overtook is dropped.
    private var sourceGeneration = 0
    private var sourceReload: Task<Void, Never>?
    // The rows the detectors read; a rebuild never sends past them.
    private var rowCap: Int?
    // The column choices the snapshot was built with; a snapshot built for others is never sent.
    private var builtColumns: [ShareColumnChoice]?
    private var rebuild: Task<Void, Never>?
    private var scannedSQL: String?
    private var work: [Task<Void, Never>] = []
    private var isClosed = false

    init(
        request: ShareRequest,
        destination: @escaping @MainActor (String) async -> URL?,
        writer: @escaping @Sendable (ShareDraft, URL) async throws -> Void = { try await SharedSnapshotFile.write($0, to: $1) }
    ) {
        self.request = request
        self.destination = destination
        self.writer = writer
        self.title = Self.clipped(request.title, to: ShareDraft.titleLimit)
        sourceObservation = request.sourceChanges?.sink { [weak self] in
            self?.sourceChanged()
        }
        scanSQL(request.sql)
    }

    // The sheet went away: nothing it started may finish into a closed sheet or onto the clipboard.
    func close() {
        isClosed = true
        work.forEach { $0.cancel() }
        work.removeAll()
    }

    private func track(_ task: Task<Void, Never>) {
        work.removeAll { $0.isCancelled }
        work.append(task)
    }

    // MARK: - Loading

    func load() async {
        await loadSource(maxRows: SharedSnapshotFile.maxRows)
        guard !isClosed else { return }
        phase = .form
    }

    // Up to 10,000 rows of 100 columns: read, scanned and built off the main actor, once per row limit unless forced.
    private func loadSource(maxRows: Int, force: Bool = false) async {
        guard let load = request.loadResult, force || sourceMaxRows != maxRows else { return }
        sourceGeneration += 1
        let generation = sourceGeneration
        requestedMaxRows = maxRows
        let loaded = await load(maxRows)
        guard !Task.isCancelled, !isClosed, generation == sourceGeneration else { return }
        guard let loaded else {
            isResultGone = true
            return
        }
        isResultGone = false
        // The old snapshot and choices belong to the rows being replaced: nothing built from them is sent.
        let previous = columns
        rebuild?.cancel()
        source = loaded
        snapshot = nil
        builtColumns = nil
        rowCap = nil
        columns = []
        scanSQL(loaded.sql)
        let prepare = Task.detached(priority: .userInitiated) {
            ShareColumnChoice.prepare(loaded, maxRows: maxRows, keeping: previous)
        }
        let prepared = await withTaskCancellationHandler {
            await prepare.value
        } onCancel: {
            prepare.cancel()
        }
        guard let prepared, !isClosed, generation == sourceGeneration else { return }
        sourceMaxRows = maxRows
        isSourceStale = false
        rowCap = prepared.rowCap
        columns = prepared.columns
        snapshot = prepared.snapshot
        builtColumns = prepared.columns
    }

    // A masking rule saved in another window masked the rows again: Create waits for them to be read once more.
    private func sourceChanged() {
        guard !isClosed, request.kind == .result, let maxRows = requestedMaxRows else { return }
        isSourceStale = true
        sourceReload?.cancel()
        let task = Task { await loadSource(maxRows: maxRows, force: true) }
        sourceReload = task
        track(task)
    }

    private func buildSnapshot() async {
        guard let source, let rowCap else { return }
        let generation = sourceGeneration
        let choices = columns
        let shared = choices.compactMap(\.sharedColumn)
        let build = Task.detached(priority: .userInitiated) {
            ShareSnapshotBuilder.build(source, maxRows: rowCap, columns: shared)
        }
        let built = await withTaskCancellationHandler {
            await build.value
        } onCancel: {
            build.cancel()
        }
        guard let built, !Task.isCancelled, !isClosed, choices == columns, generation == sourceGeneration else { return }
        snapshot = built
        builtColumns = choices
    }

    private func scanSQL(_ sql: String) {
        guard sql != scannedSQL else { return }
        scannedSQL = sql
        let scan = Task.detached(priority: .utility) {
            (SecretScanner.scanSQL(sql), SensitiveDataDetector.personalData(inSQL: sql))
        }
        track(Task { [weak self] in
            let (hits, personalData) = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard let self, self.scannedSQL == sql else { return }
            var kinds: [SecretKind] = []
            for hit in hits where !kinds.contains(hit.kind) {
                kinds.append(hit.kind)
            }
            self.sqlSecretKinds = kinds
            self.sqlPersonalData = personalData
        })
    }

    // MARK: - Columns

    func setAction(_ action: ShareColumnChoice.Action, forColumn index: Int) {
        update(column: index) { $0.choosing(action) }
    }

    func setStyle(_ style: MaskingStyle, forColumn index: Int) {
        update(column: index) { $0.choosing(style: style) }
    }

    private func update(column index: Int, _ change: (ShareColumnChoice) -> ShareColumnChoice?) {
        guard let position = columns.firstIndex(where: { $0.index == index }),
              let changed = change(columns[position]), changed != columns[position]
        else { return }
        columns[position] = changed
        rebuild?.cancel()
        let task = Task { await buildSnapshot() }
        rebuild = task
        track(task)
    }

    var isSnapshotTooLarge: Bool {
        snapshot == .tooLarge
    }

    var isEveryColumnRemoved: Bool {
        snapshot == .noColumns && builtColumns == columns
    }

    // Also while a change to the columns or the rules is rebuilding the snapshot, so Create never sends values masked
    // the old way.
    var isPreparingRows: Bool {
        request.kind == .result && (snapshot == nil || builtColumns != columns || isSourceStale)
    }

    var resultGoneMessage: String? {
        guard request.kind == .result, isResultGone else { return nil }
        return String(localized: "This result is no longer open, so there are no rows to share.")
    }

    var sharedSQL: String {
        source?.sql ?? request.sql
    }

    // A table view the host cannot write as SQL shares its rows alone.
    var hasSharedSQL: Bool {
        !sharedSQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var sqlTooLongMessage: String? {
        guard !(isResult && hidesSQL), sharedSQL.utf8.count > ShareDraft.sqlLimit else { return nil }
        return String(
            format: String(localized: "This query is too long to share. A shared file holds up to %@ of SQL."),
            ByteCountFormatter.string(fromByteCount: Int64(ShareDraft.sqlLimit), countStyle: .memory)
        )
    }

    var passwordMessage: String? {
        guard !password.isEmpty else { return nil }
        if password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "A password can't be only whitespace.")
        }
        let sent = password
        guard sent.unicodeScalars.count > ShareDraft.passwordLimit else { return nil }
        return String(
            format: String(localized: "A password can be up to %lld characters."),
            locale: .current,
            Int64(ShareDraft.passwordLimit)
        )
    }

    var canCreate: Bool {
        phase == .form && !isCreating && !isSnapshotTooLarge && !isEveryColumnRemoved && !isPreparingRows
            && !isResultGone && sqlTooLongMessage == nil && passwordMessage == nil && (isResult || hasSharedSQL)
    }

    func create() async {
        guard canCreate else { return }
        isCreating = true
        failureMessage = nil
        defer { isCreating = false }
        guard let url = await destination(title), !isClosed else { return }
        // The save panel may remain open while another window changes a masking rule.
        guard let draft = makeDraft() else { return }
        do {
            try await writer(draft, url)
            guard !isClosed else { return }
            phase = .created(url)
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    func makeDraft() -> ShareDraft? {
        guard phase == .form, !isSourceStale, !isResultGone, passwordMessage == nil, sqlTooLongMessage == nil else { return nil }
        let snapshotValue: ShareSnapshot?
        switch (request.kind, snapshot) {
        case (.result, .snapshot(let built)) where builtColumns == columns:
            snapshotValue = built
        case (.result, _):
            return nil
        case (.query, _):
            snapshotValue = nil
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShareDraft(
            kind: request.kind,
            sql: sharedSQL,
            title: Self.clipped(title.trimmingCharacters(in: .whitespacesAndNewlines), to: ShareDraft.titleLimit),
            note: trimmedNote.isEmpty ? nil : Self.clipped(trimmedNote, to: ShareDraft.noteLimit),
            dialect: request.dialect,
            expiry: expiry,
            hidesSQL: request.kind == .result && hasSharedSQL ? hidesSQL : nil,
            password: password.isEmpty ? nil : password,
            snapshot: snapshotValue
        )
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
    }

    var isResult: Bool {
        request.kind == .result
    }

    var previewColumns: [ShareSnapshot.Column] {
        guard case .snapshot(let built) = snapshot else { return [] }
        return built.columns
    }

    var previewRows: [[ShareCell]] {
        guard case .snapshot(let built) = snapshot else { return [] }
        return Array(built.rows.prefix(Self.previewRowCount))
    }

    var capNote: String? {
        guard case .snapshot(let built) = snapshot, built.isTruncated else { return nil }
        guard let total = built.rowCount else {
            return String(
                format: String(localized: "Shares the first %lld rows of a larger result."),
                locale: .current,
                Int64(built.rows.count)
            )
        }
        return String(
            format: String(localized: "Shares the first %1$lld of %2$lld rows."),
            locale: .current,
            Int64(built.rows.count),
            Int64(total)
        )
    }

    var secretWarnings: [String] {
        guard request.kind == .query || !hidesSQL else { return [] }
        return sqlSecretKinds.map { kind in
            String(
                format: String(localized: "This query may contain a secret (%@). Anyone who opens the file can read it."),
                kind.displayName
            )
        }
    }

    // Only columns sent as they are: a masked or removed one gives nothing away.
    var columnWarning: String? {
        let kept = SecretScanner.scanColumns(columns.filter { $0.action == .keep }.map(\.name))
        guard !kept.isEmpty else { return nil }
        return String(
            format: String(localized: "Some columns may hold secrets: %@."),
            ListFormatter.localizedString(byJoining: kept)
        )
    }

    // The first kept columns up to the snapshot's cap; the rest are not sent.
    private var sentColumns: ArraySlice<ShareColumnChoice> {
        columns.filter { $0.action != .remove }.prefix(ShareSnapshotBuilder.maxColumns)
    }

    var isColumnCapped: Bool {
        columns.filter { $0.action != .remove }.count > ShareSnapshotBuilder.maxColumns
    }

    var columnCapNote: String? {
        guard isColumnCapped else { return nil }
        return String(
            format: String(localized: "Shares the first %lld columns."),
            locale: .current,
            Int64(ShareSnapshotBuilder.maxColumns)
        )
    }

    var columnSummary: String {
        let masked = sentColumns.filter { $0.action == .mask }.count
        let removed = columns.filter { $0.action == .remove }.count
        return String(
            format: String(localized: "%1$lld columns masked, %2$lld removed."),
            locale: .current,
            Int64(masked),
            Int64(removed)
        )
    }

    var hasDetections: Bool {
        columns.contains { $0.detection != nil }
    }

    // Only while Hide SQL is off and there is SQL to hide.
    var hideSQLSuggestion: String? {
        guard request.kind == .result, hasSharedSQL, !hidesSQL, !sqlPersonalData.isEmpty else { return nil }
        return String(
            format: String(localized: "This query contains what looks like personal data (%@). Turn on Hide SQL to keep the query private."),
            ListFormatter.localizedString(byJoining: sqlPersonalData.map(\.displayName))
        )
    }
}

extension ShareSheetModel {
    static func live(_ request: ShareRequest) -> ShareSheetModel {
        ShareSheetModel(request: request, destination: { title in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [SharedSnapshotFile.contentType]
            panel.canCreateDirectories = true
            let fileName = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            panel.nameFieldStringValue = (fileName.isEmpty ? String(localized: "Shared Query") : fileName)
                + "." + SharedSnapshotFile.fileExtension
            return await panel.begin() == .OK ? panel.url : nil
        })
    }
}
