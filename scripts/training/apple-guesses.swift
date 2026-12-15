// Writes, for each case in a JSON list with "input", the words Apple's spell checker flags and
// its first eight guesses for each: [[word, [guesses]], ...]. A word the American dictionary
// flags is left out when a British, Australian, Canadian, Indian, New Zealand or South African
// dictionary accepts it, as the app does, so "favourite" is not treated as a mistake.
//
// Usage: swiftc -O scripts/training/apple-guesses.swift -o apple-guesses && ./apple-guesses CASES.json OUT.json
import AppKit

let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [[String: Any]]
let checker = NSSpellChecker.shared
let regional = ["en_GB", "en_AU", "en_CA", "en_IN", "en_NZ", "en_ZA"]
var all: [[[Any]]] = []
for item in cases {
    let sentence = item["input"] as! String
    let text = sentence as NSString
    var offset = 0
    var found: [[Any]] = []
    while offset < text.length {
        let range = checker.checkSpelling(of: sentence, startingAt: offset, language: "en_US", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) > offset else { break }
        offset = NSMaxRange(range)
        let word = text.substring(with: range)
        let acceptedElsewhere = regional.contains { language in
            checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
        if acceptedElsewhere { continue }
        let guesses = checker.guesses(forWordRange: range, in: sentence, language: "en_US", inSpellDocumentWithTag: 0) ?? []
        found.append([word, Array(guesses.prefix(8))])
    }
    all.append(found)
}
try JSONSerialization.data(withJSONObject: all).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
