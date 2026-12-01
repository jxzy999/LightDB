//
//  SyncSettingsView.swift
//  TablePro
//

import AppKit
import SwiftUI
import TableProSyncTransport

struct SyncSettingsView: View {
    @ObservedObject private var syncCoordinator = SyncCoordinator.shared

    var body: some View {
        Form {
            if let notice = SyncStatusPresentation(status: syncCoordinator.syncStatus).notice {
                SyncNoticeSection(notice: notice)
            }

            SyncSection()
        }
        .formStyle(.grouped)
    }
}

private struct SyncNoticeSection: View {
    let notice: SyncNotice

    @ObservedObject private var syncCoordinator = SyncCoordinator.shared
    @ObservedObject private var updates = UpdateCenter.shared


    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: notice.symbolName)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(notice.title)
                        .font(.headline)

                    Text(notice.message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !notice.actions.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(notice.actions, id: \.self) { action in
                                control(for: action)
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func control(for action: SyncStatusAction) -> some View {
        switch action {
        case .tryAgain:
            Button(action.title) {
                Task { await syncCoordinator.syncNow() }
            }
            .disabled(syncCoordinator.syncStatus.isSyncing)
        case .manageStorage, .openAccountSettings:
            Button(String(localized: "Show Sync Folder")) {
                if let path = AppStorageEnvironment.shared.defaults.string(forKey: FolderSyncTransport.directoryKey) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        case .checkForUpdates:
            Button(updates.status.appUpdateTitle) {
                updates.performAppUpdateAction()
            }
            .disabled(!updates.isAppUpdateActionEnabled)
        case .uploadAgain:
            Button(action.title) {
                Task { await SyncCoordinator.shared.uploadAgain() }
            }
        case .turnOffSync:
            Button(String(localized: "Turn Off Sync")) {
                AppSettingsManager.shared.sync.enabled = false
            }
        }
    }
}

#Preview {
    SyncSettingsView()
        .frame(width: 640, height: 500)
}
