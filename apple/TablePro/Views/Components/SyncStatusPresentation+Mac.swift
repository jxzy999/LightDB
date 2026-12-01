//
//  SyncStatusPresentation+Mac.swift
//  TablePro
//

import Foundation
import TableProSyncTransport

internal struct SyncNotice: Equatable {
    let symbolName: String
    let title: String
    let message: String
    let actions: [SyncStatusAction]
}

// The wording for this Mac. Titles, symbols and actions come from the shared presentation, and
// CloudKit's own descriptions never reach the screen.
internal extension SyncStatusPresentation {
    var message: String? {
        guard let error = status.error else { return nil }
        return Self.message(for: error)
    }

    // The caption under the Status row. A blocker is stated at length in the notice instead.
    var statusDetail: String? {
        guard let error = status.error, error.blocker == nil else { return nil }
        return Self.message(for: error)
    }

    // A blocker carries its own Try Again in the notice, where it is offered at all.
    var offersSyncNow: Bool {
        blocker == nil
    }

    var notice: SyncNotice? {
        guard let blocker else { return nil }
        return SyncNotice(
            symbolName: symbolName,
            title: title,
            message: Self.message(for: blocker),
            actions: actions
        )
    }

    // iCloud that is not ready yet clears on its own, so it stays in Settings.
    var showsOnWelcome: Bool {
        guard let blocker else { return false }
        return blocker != .accountNotReady
    }
}

private extension SyncStatusPresentation {
    static func message(for error: SyncError) -> String {
        switch error {
        case .blocked(let blocker):
            return message(for: blocker)
        case .offline:
            return String(localized: "The sync folder is offline. Reconnect the drive or file provider to continue.")
        case .busy:
            return String(localized: "The sync folder is busy. LightDB will try again shortly.")
        case .recordsRejected(let count):
            // Two keys rather than inflection markup, which reads verbatim when a catalog lacks it.
            let template = count == 1
                ? String(
                    localized: """
                        %lld change could not be written to the sync folder. It stays on this Mac and goes again \
                        on the next sync. Everything else is up to date.
                        """
                )
                : String(
                    localized: """
                        %lld changes could not be written to the sync folder. They stay on this Mac and go again \
                        on the next sync. Everything else is up to date.
                        """
                )
            return String(format: template, count)
        case .pullNotSaved:
            return String(
                localized: "Changes from the sync folder could not be saved on this Mac. LightDB will try again on the next sync."
            )
        case .unexpected:
            return String(localized: "LightDB could not read or write the sync folder. Check that the folder is available and writable.")
        }
    }

    static func message(for blocker: SyncBlocker) -> String {
        switch blocker {
        case .storageFull:
            return String(localized: "The sync folder is full. Free up space before syncing again.")
        case .signedOut, .accountNotReady, .accountRestricted, .unavailable:
            return String(localized: "Check access to the sync folder and try again.")
        case .dataDeletedFromICloud:
            return String(localized: "The remote sync data was removed. Upload this Mac’s copy or turn off sync.")
        case .appUpdateRequired:
            return String(localized: "Update LightDB to read this sync data.")
        }
    }
}
