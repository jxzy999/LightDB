import AppKit
import Foundation
import SwiftUI

internal struct SharedQueryOpen: Equatable, Sendable {
    let sql: String
    let title: String?
}

@MainActor
internal final class SharedLinkOpener {
    struct Presentation {
        var askPassword: @MainActor (_ wrong: Bool) async -> String?
        var preview: @MainActor (SharedQuery) async -> Bool
        var openQuery: @MainActor (SharedQueryOpen) -> Void
        var tell: @MainActor (String) -> Void

        static var live: Self {
            Self(
                askPassword: { wrong in
                    let alert = NSAlert()
                    alert.messageText = wrong
                        ? String(localized: "The password is incorrect or the encrypted file is damaged.")
                        : String(localized: "Enter the password for this shared file.")
                    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
                    field.placeholderString = String(localized: "Password")
                    alert.accessoryView = field
                    alert.window.initialFirstResponder = field
                    alert.addButton(withTitle: String(localized: "Open"))
                    AlertHelper.addCancelButton(to: alert, title: String(localized: "Cancel"))
                    return await AlertHelper.response(to: alert, in: NSApp.keyWindow) == .alertFirstButtonReturn
                        ? field.stringValue : nil
                },
                preview: { shared in
                    let alert = NSAlert()
                    alert.messageText = EditorTabNameNormalizer.normalize(shared.title)
                        ?? (shared.kind == .result ? String(localized: "Shared Result") : String(localized: "Shared Query"))
                    alert.informativeText = shared.note ?? ""
                    let canOpen = shared.sql?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    if canOpen { alert.addButton(withTitle: String(localized: "Open SQL in Editor")) }
                    AlertHelper.addCancelButton(to: alert, title: String(localized: "Close"))
                    let preview = NSHostingView(rootView: SharedFilePreview(shared: shared))
                    preview.frame = NSRect(x: 0, y: 0, width: 560, height: shared.snapshot == nil ? 200 : 300)
                    alert.accessoryView = preview
                    let response = await AlertHelper.response(to: alert, in: NSApp.keyWindow)
                    return canOpen && response == .alertFirstButtonReturn
                },
                openQuery: { query in
                    if !TabRouter.shared.openSharedQuery(query) { WelcomeRouter.shared.enqueueSharedQuery(query) }
                },
                tell: { message in
                    AlertHelper.showErrorSheet(title: String(localized: "Couldn't open the shared file"),
                                               message: message, window: NSApp.keyWindow)
                }
            )
        }
    }

    static let shared = SharedLinkOpener(presentation: .live)
    private let presentation: Presentation
    private var opening: Set<URL> = []

    init(presentation: Presentation) {
        self.presentation = presentation
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Open Shared Query or Result")
        panel.allowedContentTypes = [SharedSnapshotFile.contentType]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.open(file: url) }
        }
    }

    func open(file: URL) async {
        guard file.isFileURL, opening.insert(file.standardizedFileURL).inserted else { return }
        defer { opening.remove(file.standardizedFileURL) }
        var password: String?
        while !Task.isCancelled {
            do {
                let shared = try await SharedSnapshotFile.open(file, password: password)
                guard !Task.isCancelled, await presentation.preview(shared), let sql = shared.sql,
                      !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                // Opening untrusted SQL only fills a new editor. Executing it requires a separate user action.
                presentation.openQuery(SharedQueryOpen(sql: sql, title: EditorTabNameNormalizer.normalize(shared.title)))
                return
            } catch let failure as ShareFailure where failure == .passwordRequired || failure == .passwordWrong {
                guard let entered = await presentation.askPassword(failure == .passwordWrong) else { return }
                password = entered
            } catch {
                if !Task.isCancelled { presentation.tell(error.localizedDescription) }
                return
            }
        }
    }
}

private struct SharedFilePreview: View {
    let shared: SharedQuery
    @State private var page = 0
    private let pageSize = 25

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let snapshot = shared.snapshot {
                let start = page * pageSize
                let end = min(start + pageSize, snapshot.rows.count)
                ScrollView(.vertical) {
                    SharePreviewGrid(columns: snapshot.columns, rows: Array(snapshot.rows[start..<end]), showsFullValues: true)
                }
                HStack {
                    let total = snapshot.rowCount ?? snapshot.rows.count
                    Text(String(format: String(localized: "Rows %1$lld–%2$lld of %3$lld"),
                                Int64(snapshot.rows.isEmpty ? 0 : start + 1), Int64(end), Int64(total)))
                    if snapshot.isTruncated {
                        Image(systemName: "ellipsis").help(String(localized: "The saved snapshot contains part of the result."))
                    }
                    Spacer()
                    Button { page -= 1 } label: { Label("Previous Page", systemImage: "chevron.left") }
                        .disabled(page == 0)
                    Button { page += 1 } label: { Label("Next Page", systemImage: "chevron.right") }
                        .disabled(end == snapshot.rows.count)
                }
                .labelStyle(.iconOnly)
                if let sql = shared.sql, !sql.isEmpty {
                    DisclosureGroup(String(localized: "SQL")) { sqlPreview(sql) }
                }
            } else if let sql = shared.sql {
                sqlPreview(sql)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sqlPreview(_ sql: String) -> some View {
        ScrollView {
            Text(verbatim: sql).font(.body.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
