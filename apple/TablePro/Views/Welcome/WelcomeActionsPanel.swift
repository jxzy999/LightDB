import SwiftUI
import TableProSyncTransport

struct WelcomeActionsPanel: View {
    @ObservedObject private var updates = UpdateCenter.shared
    @ObservedObject private var syncCoordinator = SyncCoordinator.shared
    let onNewConnection: () -> Void
    let onOpenFile: () -> Void
    let onImportFromURL: () -> Void
    let onImportFromApp: () -> Void
    let onImportFromAWS: () -> Void
    let onImportConnectionsFile: () -> Void
    let onOpenProjectFolder: () -> Void

    // Captured once: the same appearance that reads the stored value overwrites it.
    @State private var showsWhatsNew: Bool?

    var body: some View {
        VStack(spacing: 0) {
            identity
                .padding(.top, 28)

            Spacer(minLength: 24)

            actions
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: recordAppVersion)
    }

    private var identity: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 8, x: 0, y: 4)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(verbatim: "LightDB")
                    .font(.title2.weight(.semibold))

                Text(String(format: String(localized: "Version %@"), Bundle.main.displayVersion))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("welcome-version-line")

                if let title = updates.status.indicatorTitle {
                    Button(title) {
                        updates.performPrimaryAction()
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help(updates.status.indicatorHelp ?? "")
                    .accessibilityIdentifier("welcome-update-link")
                }

                if showsWhatsNew == true {
                    Button(String(format: String(localized: "What's New in %@"), Bundle.main.appVersion)) {
                        NSApp.sendAction(#selector(AppDelegate.openChangelog(_:)), to: nil, from: nil)
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                    .accessibilityIdentifier("welcome-updated-line")
                }
            }

            syncLine
                .font(.subheadline)
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            Button(action: onNewConnection) {
                Text("New Connection…")
                    .frame(maxWidth: .infinity)
            }

            Button(action: onOpenFile) {
                Text("Open File…")
                    .frame(maxWidth: .infinity)
            }

            WelcomeImportMenuButton(actions: WelcomeImportActions(
                importConnectionsFile: onImportConnectionsFile,
                importFromURL: onImportFromURL,
                importFromApp: onImportFromApp,
                importFromAWS: onImportFromAWS,
                openProjectFolder: onOpenProjectFolder
            ))
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }

    private func recordAppVersion() {
        guard showsWhatsNew == nil else { return }
        showsWhatsNew = WhatsNewNotice(bundle: .main, defaults: AppStorageEnvironment.shared.defaults).recordLaunch()
    }

    // Only a blocker that stops uploads until the person acts; the Sync pane explains it.
    @ViewBuilder
    private var syncLine: some View {
        let presentation = SyncStatusPresentation(status: syncCoordinator.syncStatus)
        if presentation.showsOnWelcome {
            Button(presentation.title) {
                WindowOpener.shared.openSettings(tab: .sync)
            }
            .buttonStyle(.link)
            .help(presentation.message ?? "")
            .accessibilityIdentifier("welcome-sync-line")
        }
    }
}
