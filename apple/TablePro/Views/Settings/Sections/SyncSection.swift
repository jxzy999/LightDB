//
//  SyncSection.swift
//  TablePro
//

import AppKit
import SwiftUI
import TableProSyncTransport

struct SyncSection: View {
    @AppStorage(FolderSyncTransport.directoryKey, store: AppStorageEnvironment.shared.defaults) private var directory = ""
    @State private var folderError: String?
    @ObservedObject private var settingsManager = AppSettingsManager.shared
    @ObservedObject private var syncCoordinator = SyncCoordinator.shared

    var body: some View {
        Section {
            LabeledContent(String(localized: "Sync Folder")) {
                if !directory.isEmpty {
                    Text(directory).lineLimit(1).truncationMode(.middle).help(directory)
                }
                Button(String(localized: "Choose Folder…"), action: chooseFolder)
                    .disabled(settingsManager.sync.enabled)
            }
            if let folderError {
                Text(folderError).foregroundStyle(.red)
            }
            Toggle("Sync this Mac", isOn: $settingsManager.sync.enabled)
                .disabled(directory.isEmpty)
        } header: {
            Text("Folder Sync")
        } footer: {
            Text("Choose the same shared folder on each Mac. A folder in iCloud Drive also works.")
        }

        if settingsManager.sync.enabled {
            statusSection
            categoriesSection
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            try syncCoordinator.selectFolder(folder)
            folderError = nil
        } catch {
            folderError = error.localizedDescription
        }
    }

    // MARK: - Status

    // A blocker is explained by the notice at the top of the pane, so the Status row only names it.
    private var statusSection: some View {
        let presentation = SyncStatusPresentation(status: syncCoordinator.syncStatus)
        return Section("Sync Status") {
            LabeledContent(String(localized: "Status")) {
                HStack(spacing: 4) {
                    if syncCoordinator.syncStatus.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: presentation.symbolName)
                            .foregroundStyle(presentation.isWarning ? Color.orange : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(presentation.title)
                }
            }

            if let lastSync = syncCoordinator.lastSyncDate {
                LabeledContent(String(localized: "Last Synced")) {
                    Text(lastSync, style: .relative)
                }
            }

            if presentation.offersSyncNow {
                Button(String(localized: "Sync Now")) {
                    Task { await syncCoordinator.syncNow() }
                }
                .disabled(syncCoordinator.syncStatus.isSyncing)
            }

            if let detail = presentation.statusDetail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Categories

    private var categoriesSection: some View {
        Section("Sync Categories") {
            Toggle("Connections", isOn: $settingsManager.sync.syncConnections)
                .onChange(of: settingsManager.sync.syncConnections) { newValue in
                    if !newValue, settingsManager.sync.syncPasswords {
                        settingsManager.sync.syncPasswords = false
                    }
                }

            if settingsManager.sync.syncConnections && KeychainHelper.supportsSynchronizableItems {
                Toggle("Passwords", isOn: $settingsManager.sync.syncPasswords)
                    .help("Syncs passwords via iCloud Keychain (end-to-end encrypted).")
                    .padding(.leading, 20)

                Text("Only affects new saves. Re-save a password to update its sync.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }

            Toggle("Groups & Tags", isOn: $settingsManager.sync.syncGroupsAndTags)
            Toggle("SSH Profiles", isOn: $settingsManager.sync.syncSSHProfiles)
            Toggle("Credential Profiles", isOn: $settingsManager.sync.syncCredentialProfiles)
            Toggle("Settings", isOn: $settingsManager.sync.syncSettings)
            Toggle("Table Favorites", isOn: $settingsManager.sync.syncTableFavorites)
            Toggle("Table Folders", isOn: $settingsManager.sync.syncTableFolders)
            Toggle("Database Favorites", isOn: $settingsManager.sync.syncDatabaseFavorites)
            Toggle("Saved Queries", isOn: $settingsManager.sync.syncSQLFavorites)
        }
    }
}
