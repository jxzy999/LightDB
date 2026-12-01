//
//  ShareModels.swift
//  TablePro
//

import Foundation

internal enum ShareKind: String, Codable, Equatable, Sendable {
    case query
    case result
}

internal enum ShareExpiry: String, CaseIterable, Identifiable, Equatable, Sendable {
    case oneDay = "1d"
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case never

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .oneDay: String(localized: "1 day")
        case .sevenDays: String(localized: "7 days")
        case .thirtyDays: String(localized: "30 days")
        case .never: String(localized: "Never")
        }
    }
}

// A cell as the core writes it: numbers and JSON documents go as their exact text, never through a Double.
internal enum ShareCell: Equatable, Sendable {
    case null
    case bool(Bool)
    // A JSON number token, digits exactly as the database gave them.
    case number(String)
    case string(String)
    // A JSON document, written as its own text so its key order and digits survive.
    case document(String)
    case array([ShareCell])
}

internal struct ShareSnapshot: Equatable, Sendable {
    struct Column: Codable, Equatable, Sendable {
        let name: String
        let type: String?
        var masked: MaskingStyle?
    }

    let columns: [Column]
    let rows: [[ShareCell]]
    // The result's true total, at least rows.count; nil when more rows exist and nobody counted them.
    let rowCount: Int?

    var isTruncated: Bool {
        guard let rowCount else { return true }
        return rowCount > rows.count
    }
}

internal struct ShareDraft: Equatable, Sendable {
    static let titleLimit = 200
    static let noteLimit = 2_000
    static let passwordLimit = 128
    static let sqlLimit = 262_144

    let kind: ShareKind
    let sql: String
    let title: String
    let note: String?
    let dialect: String?
    let expiry: ShareExpiry
    let hidesSQL: Bool?
    let password: String?
    let snapshot: ShareSnapshot?
}

internal struct SharedQuery: Equatable, Sendable {
    let kind: ShareKind
    let title: String
    let note: String?
    let sql: String?
    let snapshot: ShareSnapshot?
}

internal enum ShareFailure: LocalizedError, Equatable, Sendable {
    case snapshotTooLarge
    case invalid
    case expired
    case passwordRequired
    case passwordWrong

    var errorDescription: String? {
        switch self {
        case .snapshotTooLarge: String(localized: "This result is too large to share.")
        case .invalid: String(localized: "This file is not a supported shared query or result.")
        case .expired: String(localized: "This shared file has expired.")
        case .passwordRequired: String(localized: "Enter the password for this shared file.")
        case .passwordWrong: String(localized: "The password is incorrect or the encrypted file is damaged.")
        }
    }
}
