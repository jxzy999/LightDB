//
//  TeamLibraryPublishing.swift
//  TablePro
//

import AppKit

internal enum TeamLibraryPublishOutcome: Equatable {
    case declined
    case finished(TeamLibraryPublishResult)
    case failed(TeamLibraryPublishError)
}

// What the welcome window and the Favorites sidebar say once a publish to the team library ends.
internal enum TeamLibraryPublishing {
    struct Message: Equatable {
        let title: String
        let text: String
        let isError: Bool
    }

    // A publish that went through says nothing: the section shows the items once the pull after the push lands.
    static func message(for result: TeamLibraryPublishResult) -> Message? {
        switch result {
        case .published, .unchanged, .conflicts:
            return nil
        case .queued(let failure):
            return Message(
                title: String(localized: "Not published yet"),
                text: String(format: String(localized: "%@ LightDB will retry when the shared folder is available."), failureText(failure)),
                isError: false
            )
        }
    }

    static func message(for error: TeamLibraryPublishError) -> Message {
        switch error {
        case .notWritable:
            return Message(
                title: String(localized: "Couldn't publish to the team library"),
                text: String(localized: "You need write access to the shared folder."),
                isError: true
            )
        case .failed(let failure):
            return Message(
                title: String(localized: "Couldn't publish to the team library"),
                text: failureText(failure),
                isError: true
            )
        }
    }

    static func failureText(_ failure: TeamLibraryFailure) -> String {
        switch failure {
        case .offline:
            return String(localized: "The shared library folder is unavailable or busy.")
        case .unreadable:
            return String(localized: "The library file could not be read. Check the file and its permissions.")
        case .fileConflict:
            return String(localized: "The file provider has conflicting versions of the library. Resolve the conflict in the shared folder, then sync again.")
        case .folderChanged:
            return String(localized: "The library in this folder has changed. Choose the folder again to open its library.")
        case .writeForbidden:
            return String(localized: "You need write access to the shared folder.")
        case .refused(let item?):
            return String(
                format: String(localized: "The team library refused “%@”. It may be too large or hold a field the library never stores."),
                item
            )
        case .refused(nil):
            return String(localized: "The team library refused the change. It may be too large or hold a field the library never stores.")
        }
    }

    @MainActor
    static func present(_ message: Message, in window: NSWindow? = nil) {
        if message.isError {
            AlertHelper.showErrorSheet(title: message.title, message: message.text, window: window)
        } else {
            AlertHelper.showInfoSheet(title: message.title, message: message.text, window: window)
        }
    }

    @MainActor
    static func present(_ outcome: TeamLibraryPublishOutcome, showConflicts: () -> Void) {
        switch outcome {
        case .declined:
            return
        case .finished(.conflicts):
            showConflicts()
        case .finished(let result):
            if let message = message(for: result) {
                present(message)
            }
        case .failed(let error):
            present(message(for: error))
        }
    }
}
