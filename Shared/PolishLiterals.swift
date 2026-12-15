import Foundation

/// Keep links, addresses, inline code and quoted terms out of spelling,
/// sentence splitting and punctuation repair. Numbered tokens are protected
/// by the same rule as model numbers. Nothing is saved between calls.
struct PolishLiterals {
    enum Failure: Error { case changedLiteral }

    // A single trailing capital looks like an initial to NLTokenizer and
    // prevents a following period from ending the sentence.
    private static let marker = try! NSRegularExpression(pattern: #"SP\d+Text"#)

    static func containsMarker(_ word: String) -> Bool {
        marker.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
    }

    static func endsInLiteral(_ masked: String) -> Bool {
        let range = NSRange(masked.startIndex..., in: masked)
        return marker.matches(in: masked, range: range).last.map { NSMaxRange($0.range) == range.length } ?? false
    }

    private static let pattern = try! NSRegularExpression(
        pattern: [
            #"(?:https?://|www\.)[^\s<>"“”]*[^\s<>"“”.,!?;:]"#,
            #"[\w.+-]+@[\w.-]+\.\w+"#,
            #"`[^`\r\n]+`"#,
            #"["“][\p{L}\p{N}_'-]+["”]"#,
            // A reply can be a complete sentence. Don't consume the start
            // of an address in a phrase like "uh oh@example.org".
            #"\buh(?:\h+|[-‑])(?:uh|huh|oh)\b(?![\w.+-]*@)"#,
            marker.pattern, // Escape any marker already present in the user's text.
        ].joined(separator: "|"),
        options: .caseInsensitive
    )

    let masked: String
    private let originals: [String]

    init(_ text: String) {
        let source = text as NSString
        let matches = Self.pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        originals = matches.map { source.substring(with: $0.range) }
        let result = NSMutableString(string: text)
        for (index, match) in matches.enumerated().reversed() {
            result.replaceCharacters(in: match.range, with: "SP\(index)Text")
        }
        masked = result as String
    }

    func restored(in text: String) throws -> String {
        guard !originals.isEmpty else { return text }
        let source = text as NSString
        let matches = Self.marker.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard matches.count == originals.count else { throw Failure.changedLiteral }
        let result = NSMutableString(string: text)
        for (index, match) in matches.enumerated().reversed() {
            guard source.substring(with: match.range) == "SP\(index)Text" else { throw Failure.changedLiteral }
            result.replaceCharacters(in: match.range, with: originals[index])
        }
        return result as String
    }
}
