import Foundation

/// Every Record and Polish, kept in the App Group so the keyboard can add to it
/// and the app can show it. One JSON line per change, appended, so a keyboard
/// iOS kills mid-write can lose at most its own last line.
enum History {
    struct Entry: Codable, Identifiable, Equatable {
        enum Kind: String, Codable {
            case record
            case polish
        }

        let id: UUID
        let date: Date
        let kind: Kind
        /// What was said (Record) or what was in the text box (Polish).
        let before: String
        /// What was typed.
        let after: String
        /// Set when Undo took this change back.
        var undone = false
    }

    /// One line of the file: a new entry, an undo of one, or a deletion.
    private struct Line: Codable {
        var entry: Entry?
        var undo: UUID?
        var delete: UUID?
    }

    static var url: URL { AppGroup.container.appendingPathComponent("history.jsonl") }

    static func add(_ entry: Entry) {
        append(Line(entry: entry))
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
            } else if let id = line.undo {
                entries[id]?.undone = true
            } else if let id = line.delete {
                entries[id] = nil
            }
        }
        return order.reversed().compactMap { entries[$0] }
    }

    private static func append(_ line: Line) {
        var data = try! JSONEncoder().encode(line)
        data.append(UInt8(ascii: "\n"))
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? data.write(to: url)
            return
        }
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    }
}
