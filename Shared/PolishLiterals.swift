import Foundation

/// Keep links, addresses, inline code and quoted terms out of spelling,
/// sentence splitting and punctuation repair. Numbered tokens are protected
/// by the same rule as model numbers. Nothing is saved between calls.
struct PolishLiterals {
    enum Failure: Error { case changedLiteral }

    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i)(?:https?://|www\.)[^\s<>"“”]+|[\w.+-]+@[\w.-]+\.\w+|`[^`\r\n]+`|["“][\p{L}\p{N}_'-]+["”]|SP\d+X"#
    )
    private static let marker = try! NSRegularExpression(pattern: #"SP\d+X"#)

    let masked: String
    private let originals: [String]

    init(_ text: String) {
        let source = text as NSString
        let matches = Self.pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        originals = matches.map { source.substring(with: $0.range) }
        let result = NSMutableString(string: text)
        for (index, match) in matches.enumerated().reversed() {
            result.replaceCharacters(in: match.range, with: "SP\(index)X")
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
            guard source.substring(with: match.range) == "SP\(index)X" else { throw Failure.changedLiteral }
            result.replaceCharacters(in: match.range, with: originals[index])
        }
        return result as String
    }
}
