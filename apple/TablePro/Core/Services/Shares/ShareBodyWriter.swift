import Foundation

internal enum ShareBodyWriter {
    // The contract's maxLength for a dialect, and for a column's name and type, in Unicode scalars.
    static let dialectLimit = 40
    static let columnTextLimit = 256

    static func body(_ draft: ShareDraft, now: Date = Date()) -> Data {
        var json = "{"
        var first = true
        func field(_ name: String, _ value: String) {
            json += (first ? "" : ",") + quoted(name) + ":" + value
            first = false
        }
        field("format_version", "1")
        field("kind", quoted(draft.kind.rawValue))
        if draft.kind == .query || draft.hidesSQL != true { field("sql", quoted(draft.sql)) }
        if !draft.title.isEmpty { field("title", quoted(draft.title)) }
        if let note = draft.note { field("note", quoted(note)) }
        if let dialect = draft.dialect { field("dialect", quoted(clipped(dialect, to: dialectLimit))) }
        let days: Int? = switch draft.expiry {
        case .oneDay: 1
        case .sevenDays: 7
        case .thirtyDays: 30
        case .never: nil
        }
        if let days {
            field("expires_at", String(Int64(now.timeIntervalSince1970) + Int64(days * 86_400)))
        }
        if let snapshot = draft.snapshot { field("snapshot", self.snapshot(snapshot)) }
        json += "}"
        return Data(json.utf8)
    }

    static func snapshot(_ snapshot: ShareSnapshot) -> String {
        let columns = snapshot.columns.map { column in
            var object = "{\"name\":" + quoted(clipped(column.name, to: columnTextLimit))
            if let type = column.type {
                object += ",\"type\":" + quoted(clipped(type, to: columnTextLimit))
            }
            // The style names are the contract's ShareMaskStyle values.
            if let masked = column.masked {
                object += ",\"masked\":" + quoted(masked.rawValue)
            }
            return object + "}"
        }
        let rows = snapshot.rows.map { row in "[" + row.map(cell).joined(separator: ",") + "]" }
        var json = "{\"columns\":[" + columns.joined(separator: ",") + "],\"rows\":[" + rows.joined(separator: ",") + "]"
        // The count when more rows exist than were sent; more_rows when they exist and nobody counted them.
        if let total = snapshot.rowCount {
            if total > snapshot.rows.count {
                json += ",\"row_count\":\(total)"
            }
        } else {
            json += ",\"more_rows\":true"
        }
        return json + "}"
    }

    static func cell(_ cell: ShareCell) -> String {
        switch cell {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let token), .document(let token): return token
        case .string(let text): return quoted(text)
        case .array(let cells): return "[" + cells.map(self.cell).joined(separator: ",") + "]"
        }
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        result.unicodeScalars.reserveCapacity(text.unicodeScalars.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
    }
}
