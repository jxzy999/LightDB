//
//  ShareSheet.swift
//  TablePro
//

import SwiftUI

internal struct ShareSheet: View {
    @StateObject private var model: ShareSheetModel
    @Environment(\.dismiss) private var dismiss

    init(model: @autoclosure @escaping () -> ShareSheetModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(model.isResult ? String(localized: "Share Result") : String(localized: "Share Query"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .accessibilityAddTraits(.isHeader)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            DialogFooter {
                actions
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: model.isResult ? 640 : 480)
        .interactiveDismissDisabled(model.isCreating)
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.small).accessibilityLabel(Text("Loading"))
        case .form:
            formContent
        case .created(let url):
            VStack(spacing: 12) {
                Image(systemName: "doc.badge.checkmark").font(.largeTitle).foregroundStyle(.secondary)
                Text(verbatim: url.lastPathComponent).font(.headline)
                HStack {
                    Button(String(localized: "Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    ShareLink(item: url)
                }
            }
        }
    }

    private var formContent: some View {
        Form {
            Section {
                TextField(String(localized: "Title"), text: $model.title)
                    .accessibilityIdentifier("share-sheet-title")
                TextField(String(localized: "Note"), text: $model.note, axis: .vertical)
                    .lineLimit(2...4)
                    .accessibilityIdentifier("share-sheet-note")
            }

            Section {
                Picker(String(localized: "Expires"), selection: $model.expiry) {
                    ForEach(ShareExpiry.allCases) { Text($0.displayName).tag($0) }
                }
                if model.isResult, model.hasSharedSQL {
                    Toggle(String(localized: "Hide SQL"), isOn: $model.hidesSQL)
                        .accessibilityIdentifier("share-sheet-hide-sql")
                    if let suggestion = model.hideSQLSuggestion {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            NoticeLabel(suggestion)
                            Spacer(minLength: 8)
                            Button(String(localized: "Hide SQL")) { model.hidesSQL = true }
                                .accessibilityHint(Text("Omits the SQL from the saved file."))
                                .accessibilityIdentifier("share-sheet-hide-sql-suggestion")
                        }
                    }
                } else if model.isResult {
                    Text("This table view has no SQL to share. The file includes its rows.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SecureField(String(localized: "File password (optional)"), text: $model.password)
                    .accessibilityIdentifier("share-sheet-password")
                if let message = model.passwordMessage {
                    NoticeLabel(message, severity: .error)
                        .accessibilityIdentifier("share-sheet-password-message")
                }
            }

            if model.isResult {
                previewSection
                if !model.columns.isEmpty {
                    columnsSection
                }
            }

            if let message = model.sqlTooLongMessage {
                Section {
                    NoticeLabel(message, severity: .error)
                        .accessibilityIdentifier("share-sheet-sql-too-long")
                }
            }

            if !model.secretWarnings.isEmpty || model.columnWarning != nil {
                Section {
                    ForEach(model.secretWarnings, id: \.self) { warning in
                        NoticeLabel(warning)
                    }
                    if let warning = model.columnWarning {
                        NoticeLabel(warning)
                    }
                }
            }

            if let failure = model.failureMessage {
                Section {
                    NoticeLabel(failure, severity: .error)
                        .accessibilityIdentifier("share-sheet-error")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.isCreating)
    }

    private var previewSection: some View {
        Section {
            if let message = model.resultGoneMessage {
                NoticeLabel(message, severity: .error)
                    .accessibilityIdentifier("share-sheet-result-gone")
            } else if model.isSnapshotTooLarge {
                NoticeLabel(String(localized: "This result is too large to share."), severity: .error)
            } else if model.isEveryColumnRemoved {
                NoticeLabel(String(localized: "Keep or mask at least one column to share."), severity: .error)
                    .accessibilityIdentifier("share-sheet-no-columns")
            } else {
                SharePreviewGrid(columns: model.previewColumns, rows: model.previewRows)
                if let note = model.capNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("share-sheet-cap-note")
                }
                if let note = model.columnCapNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("share-sheet-column-cap-note")
                }
            }
        } header: {
            Text("Rows that will be shared")
        }
    }

    private var columnsSection: some View {
        Section {
            ForEach(model.columns) { column in
                ShareColumnRow(
                    column: column,
                    action: Binding(get: { column.action }, set: { model.setAction($0, forColumn: column.index) }),
                    style: Binding(get: { column.style }, set: { model.setStyle($0, forColumn: column.index) })
                )
            }
        } header: {
            Text("Columns")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.columnSummary)
                    .accessibilityIdentifier("share-sheet-column-summary")
                if model.hasDetections {
                    Text("LightDB masked columns that look sensitive. Check them before sharing.")
                        .accessibilityIdentifier("share-sheet-detection-notice")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.phase {
        case .created:
            Button(String(localized: "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
        case .loading, .form:
            if model.isCreating { ProgressView().controlSize(.small) }
            Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isCreating)
            Button(String(localized: "Save Shared File…")) {
                Task { await model.create() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canCreate)
            .accessibilityIdentifier("share-sheet-create")
        }
    }
}

private struct ShareColumnRow: View {
    let column: ShareColumnChoice
    @Binding var action: ShareColumnChoice.Action
    @Binding var style: MaskingStyle

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker(String(format: String(localized: "Sharing for %@"), column.name), selection: $action) {
                    ForEach(ShareColumnChoice.Action.allCases) { action in
                        Text(action.displayName)
                            .tag(action)
                            .disabled(action == .keep && !column.allowsKeep)
                    }
                }
                .labelsHidden()
                .fixedSize()
                if column.action == .mask {
                    Picker(String(format: String(localized: "Mask style for %@"), column.name), selection: $style) {
                        ForEach(column.allowedStyles) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: column.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var reason: String? {
        if column.isUntraced {
            return String(localized: "Masked because LightDB cannot tell which table column this comes from.")
        }
        if column.ruleStyle != nil {
            return String(localized: "Masked by this connection's rules")
        }
        guard let detection = column.detection else { return nil }
        return String(format: String(localized: "Looks like: %@"), detection.displayName)
    }
}

internal struct SharePreviewGrid: View {
    let columns: [ShareSnapshot.Column]
    let rows: [[ShareCell]]
    var showsFullValues = false
    @State private var inspectedValue: String?

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    ForEach(columns.indices, id: \.self) { index in
                        HStack(spacing: 3) {
                            Text(verbatim: columns[index].name)
                                .lineLimit(1)
                            if columns[index].masked != nil {
                                Image(systemName: "eye.slash")
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(Text("Masked"))
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                Divider()
                ForEach(rows.indices, id: \.self) { rowIndex in
                    GridRow {
                        ForEach(columns.indices, id: \.self) { index in
                            cell(rows[rowIndex].indices.contains(index) ? rows[rowIndex][index] : .null)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(showsFullValues ? Text("Saved result rows") : Text("Rows that will be shared"))
        .popover(isPresented: Binding(get: { inspectedValue != nil }, set: { if !$0 { inspectedValue = nil } })) {
            ScrollView {
                Text(verbatim: inspectedValue ?? "").font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .frame(width: 420, height: 200)
        }
        .accessibilityIdentifier("share-sheet-preview")
    }

    @ViewBuilder
    private func cell(_ value: ShareCell) -> some View {
        switch value {
        case .null:
            Text(verbatim: "NULL")
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
        default:
            let text = Text(verbatim: Self.text(value))
                .font(.caption.monospaced())
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 200, alignment: .leading)
            if showsFullValues {
                Button { inspectedValue = ShareCellEncoder.previewText(value) } label: { text }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Show full value"))
            } else {
                text
            }
        }
    }

    private static func text(_ value: ShareCell) -> String {
        let line = ShareCellEncoder.previewText(value).prefix(200)
        return line.replacingOccurrences(of: "\n", with: " ", options: .literal)
    }
}
