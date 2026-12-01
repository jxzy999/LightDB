//
//  StructurePrimaryKeyEditor.swift
//  TablePro
//

import SwiftUI

struct StructurePrimaryKeyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var editor: StructureDefinitionEditor
    @State private var columns: [UUID]
    @State private var selected: UUID?
    private let original: [UUID]

    init(editor: StructureDefinitionEditor) {
        self.editor = editor
        let order = editor.primaryKeyColumnIDs
        original = order
        _columns = State(initialValue: order)
    }

    private var candidates: [EditableColumnDefinition] { editor.manager.primaryKeyCandidates }
    private var available: [EditableColumnDefinition] { candidates.filter { !columns.contains($0.id) } }
    private var selectedIndex: Int? { selected.flatMap { columns.firstIndex(of: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Edit Primary Key")).font(.headline)
            List(selection: $selected) {
                ForEach(columns, id: \.self) { id in
                    if let column = candidates.first(where: { $0.id == id }) {
                        Text(verbatim: column.name)
                            .accessibilityIdentifier("primary-key-member-\(column.name)")
                            .tag(id)
                    }
                }
            }
            .overlay {
                if columns.isEmpty {
                    Text(String(localized: "No Primary Key")).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel(String(localized: "Primary Key"))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("primary-key-members")
            HStack {
                Menu {
                    ForEach(available, id: \.id) { column in
                        Button {
                            columns.append(column.id)
                            selected = column.id
                        } label: { Text(verbatim: column.name) }
                    }
                } label: {
                    Label(String(localized: "Add Column"), systemImage: "plus")
                }
                .fixedSize()
                .disabled(available.isEmpty)
                .accessibilityIdentifier("primary-key-add")
                Button { removeSelected() } label: { Label(String(localized: "Remove Column"), systemImage: "minus") }
                    .labelStyle(.iconOnly)
                    .disabled(selectedIndex == nil)
                    .help(String(localized: "Remove Column"))
                    .accessibilityIdentifier("primary-key-remove")
                Spacer()
                Button { moveSelected(by: -1) } label: { Label(String(localized: "Move Up"), systemImage: "chevron.up") }
                    .labelStyle(.iconOnly)
                    .disabled(selectedIndex.map { $0 > 0 } != true)
                    .help(String(localized: "Move Up"))
                    .accessibilityIdentifier("primary-key-up")
                Button { moveSelected(by: 1) } label: { Label(String(localized: "Move Down"), systemImage: "chevron.down") }
                    .labelStyle(.iconOnly)
                    .disabled(selectedIndex.map { $0 + 1 < columns.count } != true)
                    .help(String(localized: "Move Down"))
                    .accessibilityIdentifier("primary-key-down")
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Apply")) {
                    editor.setPrimaryKeyColumns(columns)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(columns == original || !editor.canEditPrimaryKey || editor.primaryKeyColumnIDs != original)
                .accessibilityIdentifier("primary-key-apply")
            }
        }
        .padding(20)
        .frame(width: 380, height: 310)
    }

    private func removeSelected() {
        guard let index = selectedIndex else { return }
        columns.remove(at: index)
        selected = columns.indices.contains(index) ? columns[index] : columns.last
    }

    private func moveSelected(by offset: Int) {
        guard let index = selectedIndex, columns.indices.contains(index + offset) else { return }
        columns.swapAt(index, index + offset)
    }
}
