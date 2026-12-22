import Foundation

/// Puts back links, addresses, file names, code and numbers that Big Polish
/// "corrected". The model reads them as words, so a misspelling in one
/// (`/setings`, `--no-verfy`) looks like a mistake, but changing it breaks it.
///
/// The model still sees the text as written; this repairs its answer afterwards.
enum ProtectedText {
    /// The answer with every protected item as the writer typed it, or nil when one
    /// is missing and nothing in the answer looks like its changed form.
    static func restore(from input: String, in output: String) -> String? {
        let inputWords = words(in: input).map { String(input[$0]) }
        var output = output
        for item in Set(inputWords.filter(isProtected)).sorted() {
            var missing = count(of: item, in: inputWords) - self.count(of: item, in: words(in: output).map { String(output[$0]) })
            while missing > 0, !isSpelledDifferently(item, in: output) {
                guard let changed = changedForm(of: item, in: output, inputWords: inputWords) else { return nil }
                output.replaceSubrange(changed, with: item)
                missing -= 1
            }
        }
        return output
    }

    static func isProtected(_ word: String) -> Bool {
        isCode(word) || isNumber(word)
    }

    nonisolated(unsafe) private static let patterns: [Regex<Substring>] = [
        /(?i)www\..+/,
        /[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/,
        // @someone and #channel, but not "#1".
        /[@#]\w*[A-Za-z][\w.\-]*/,
        // A command's option: -b, --no-verify. "-vanilla" is a dash in a sentence.
        /-[A-Za-z]|--[A-Za-z][\w\-]*(?:=.*)?/,
        // A path or branch: /usr/bin, fix/login-bug. "and/or" and "before/during/after" are ordinary words.
        /(?:~|\.{1,2})?\/[\w.\-]+.*/,
        /(?=.*[A-Za-z])(?=.*[\d._\-])[\w.\-]+(?:\/[\w.\-]+)+\/?/,
        // Only well-known endings: "late.we" is a missing space.
        /(?i)[\w\-]+(?:\.[\w\-]+)*\.(?:com|org|net|edu|gov|io|dev|app|pdf|docx?|xlsx?|pptx?|csv|txt|json|ya?ml|xml|html?|css|jsx?|tsx?|py|swift|java|sh|sql|md|png|jpe?g|gif|svg|mp[34]|mov|wav|zip|gz|log|env)(?:[\/:?#].*)?/,
        /\.[a-z]{2,}(?:\.\w+)*/,
        // userName, but not a slipped shift key ("helLo") or iPhone.
        /[a-z]{2,}(?:[A-Z][a-z]{2,})+\d*/,
    ]

    /// Something a computer reads, where every character matters.
    static func isCode(_ word: String) -> Bool {
        // Most words are only letters; userName is the one kind of code that is too.
        guard word.contains(where: { !$0.isLetter }) || word.dropFirst().contains(where: \.isUppercase) else { return false }
        if word.contains("://") || word.contains("_") && word.contains(where: \.isLetter) || word.hasSuffix("()") { return true }
        if patterns.contains(where: { word.wholeMatch(of: $0) != nil }) { return true }
        // INV-20418, 0x80070057, but not 350ml, 21st or 1990s.
        return word.filter(\.isNumber).count >= 3 && word.contains(where: \.isLetter) && !word.contains("(")
            && word.wholeMatch(of: /[\d.,:]+['’\-]?[A-Za-z]+/) == nil
    }

    /// Three digits or more. Shorter ones may well be spelled out ("10" as "ten"), and "2" is often a word.
    private static func isNumber(_ word: String) -> Bool {
        word.filter(\.isNumber).count >= 3 && !word.contains(where: \.isLetter)
    }

    /// Whether a number is there in another layout: 1200 as 1,200, or 10:30 as 10:30am.
    private static func isSpelledDifferently(_ item: String, in output: String) -> Bool {
        guard isNumber(item) else { return false }
        let digits = item.filter(\.isNumber)
        return words(in: output).contains { output[$0].filter(\.isNumber) == digits }
    }

    private static func count(of item: String, in words: [String]) -> Int {
        words.filter { $0 == item }.count
    }

    /// The words, without the punctuation around them.
    private static func words(in text: String) -> [Range<String.Index>] {
        text.matches(of: /\S+/).compactMap { match in
            var start = match.range.lowerBound, end = match.range.upperBound
            while start < end, "([{<\"'“‘`*".contains(text[start]) { start = text.index(after: start) }
            while start < end {
                let last = text.index(before: end)
                if text[start..<end].hasSuffix("()") { break }
                guard ".,;:!?)]}>\"'”’`*…".contains(text[last]) else { break }
                end = last
            }
            return start < end ? start..<end : nil
        }
    }

    /// The one to three words of the answer closest to `item`, close enough to be it.
    private static func changedForm(of item: String, in output: String, inputWords: [String]) -> Range<String.Index>? {
        let outputRanges = words(in: output)
        let outputWords = outputRanges.map { String(output[$0]) }
        // A word the writer also typed is that word, not a changed form of this one.
        let candidates = outputWords.indices.filter {
            count(of: outputWords[$0], in: outputWords) > count(of: outputWords[$0], in: inputWords)
        }
        let target = letters(of: item)
        var best: (distance: Int, range: Range<String.Index>)?
        for start in candidates {
            for end in start..<min(start + 3, outputWords.count) where candidates.contains(end) {
                let range = outputRanges[start].lowerBound..<outputRanges[end].upperBound
                let found = letters(of: String(output[range]))
                guard abs(found.count - target.count) <= max(1, target.count / 3) else { continue }
                let distance = BigPolish.editDistance(found, target)
                if distance <= max(1, target.count / 3), distance < best?.distance ?? .max { best = (distance, range) }
            }
        }
        return best?.range
    }

    private static func letters(of word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
