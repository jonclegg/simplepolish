import Foundation

/// The sounds people make while they think, which are never worth typing.
enum Fillers {
    private static let hesitationFillers: Set<String> = [
        "um", "umm", "uh", "uhh", "er", "erm",
    ]
    private static let fillerWords: Set<String> = hesitationFillers.union(["like"])

    /// True when the text contains only spoken hesitation sounds (and optional
    /// "like" alongside them), with no real words or acronyms (such as "ER") to keep.
    static func isPureFiller(_ text: String) -> Bool {
        let rawWords = text
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
        guard !rawWords.isEmpty else { return false }
        var hasHesitation = false
        for rawWord in rawWords {
            let lowercased = rawWord.lowercased()
            if rawWord.count >= 2 && rawWord == rawWord.uppercased() && rawWord != lowercased {
                return false
            }
            guard fillerWords.contains(lowercased) else { return false }
            if hesitationFillers.contains(lowercased) { hasHesitation = true }
        }
        return hasHesitation
    }
}
