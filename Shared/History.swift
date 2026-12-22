import Foundation

/// Every Record and Polish, kept in the App Group so the keyboard can add to it
/// and the app can show it. One JSON line per change, appended, so a keyboard
/// iOS kills mid-write can lose at most its own last line.
enum History {
    struct Entry: Codable, Identifiable, Equatable {
        enum Kind: String, Codable {
            case record
            case polish
            /// Entries from when Polish and Big Polish were separate.
            case bigPolish
        }

        let id: UUID
        let date: Date
        let kind: Kind
        /// What was said (Record) or what was in the text box (Polish).
        let before: String
        /// What was typed.
        var after: String
        /// Set when Undo took this change back.
        var undone = false
    }

    /// One line of the file: a new entry, an edit, an undo, or a deletion.
    private struct Line: Codable {
        var entry: Entry?
        var edit: UUID?
        var text: String?
        var undo: UUID?
        var delete: UUID?
    }

    static var url: URL { AppGroup.container.appendingPathComponent("history.jsonl") }

    static func add(_ entry: Entry) {
        append(Line(entry: entry))
    }

    static func edit(_ id: UUID, text: String) {
        append(Line(edit: id, text: text))
    }

    static func markUndone(_ id: UUID) {
        append(Line(undo: id))
    }

    static func delete(_ id: UUID) {
        append(Line(delete: id))
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Newest first.
    static func load() -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        var entries: [UUID: Entry] = [:]
        var order: [UUID] = []
        for lineData in data.split(separator: UInt8(ascii: "\n")) {
            // A line cut off by a kill is skipped; every other line still loads.
            guard let line = try? decoder.decode(Line.self, from: Data(lineData)) else { continue }
            if let entry = line.entry {
                entries[entry.id] = entry
                order.append(entry.id)
            } else if let id = line.edit, let text = line.text {
                entries[id]?.after = text
            } else if let id = line.undo {
                entries[id]?.undone = true
            } else if let id = line.delete {
                entries[id] = nil
            }
        }
        return order.reversed().compactMap { entries[$0] }
    }

    private static func append(_ line: Line) {
        guard var data = try? JSONEncoder().encode(line) else {
            EventLog.write("history write failed: could not encode entry")
            return
        }
        data.append(UInt8(ascii: "\n"))
        // One append-mode write per line, so the app and the keyboard writing at
        // the same moment each add their line instead of overwriting the other's.
        let file = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard file >= 0 else {
            EventLog.write("history write failed: open errno=\(errno)")
            return
        }
        defer { close(file) }
        let written = data.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
        if written != data.count { EventLog.write("history write failed: wrote \(written) of \(data.count) bytes") }
    }
}
