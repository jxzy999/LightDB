import Foundation
import TableProHTTP

@MainActor
enum SoftwareUpdater {
    #if DEBUG
    nonisolated static let isUpdatingEnabled = false
    #else
    nonisolated static let isUpdatingEnabled = true
    #endif

    static func checkForUpdates() {
        guard Self.isUpdatingEnabled, let releases = URL(string: MainMenuLink.changelog) else { return }
        WebPageOpener.open(releases, scope: .https)
    }
}
