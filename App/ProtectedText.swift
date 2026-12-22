import Foundation

/// Puts back links, addresses, file names, code and numbers that Big Polish
/// "corrected". The model reads them as words, so a misspelling in one
/// (`/setings`, `--no-verfy`) looks like a mistake, but changing it breaks it.
///
/// The model still sees the text as written; this repairs its answer afterwards.
enum ProtectedText {
    /// The answer with each protected item as the writer typed it, or nil when one
    /// is missing and nothing in its place looks like its changed form.
    static func restore(from input: String, in output: String) -> String? {
        restoreCode(from: input, in: output).flatMap { restoreNumbers(from: input, in: $0) }
    }

    // MARK: Links, names and code

    private static func restoreCode(from input: String, in output: String) -> String? {
        let typed = words(in: input), answered = words(in: output)
        let items = typed.indices.filter { index in
            // "--force --force" may lose its repeat.
            isCode(typed[index].text) && (index == 0 || typed[index].text != typed[index - 1].text)
        }
        guard items.contains(where: { item in
            answered.filter { $0.text == typed[item].text }.count < typed.filter { $0.text == typed[item].text }.count
        }) else { return output }

        let places = align(typed, with: answered)
        var replacements: [(range: Range<String.Index>, item: String)] = []
        for item in items {
            let text = typed[item].text
            if let place = places[item], isChangedForm(answered[place].text, of: text) {
                if !isCapitalized(answered[place].text, from: text), answered[place].text != text {
                    replacements.append((answered[place].range, text))
                }
                continue
            }
            // Between the nearest words that came through: userName as "user name".
            let after = places[..<item].last { $0 != nil }.flatMap { $0 } ?? -1
            let before = places[(item + 1)...].first { $0 != nil }.flatMap { $0 } ?? answered.count
            if let range = splitForm(of: text, among: answered[max(0, after)..<max(after, before, 0)], in: output) {
                // "dinnerThen" as "dinner. Then" was a missing space, not a name.
                if !output[range].contains(where: { ".!?".contains($0) }) { replacements.append((range, text)) }
            } else if !mayBePunctuation(text) {
                return nil
            }
        }
        var output = output
        for (range, item) in replacements.reversed() { output.replaceSubrange(range, with: item) }
        return output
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
        /(?i)[\w\-]+(?:\.[\w\-]+)*\.(?:com|org|net|edu|gov|io|co|ai|uk|dev|app|pdf|docx?|xlsx?|pptx?|csv|txt|json|ya?ml|xml|html?|css|jsx?|tsx?|py|swift|java|sh|sql|md|png|jpe?g|gif|svg|mp[34]|mov|wav|zip|gz|log|env)(?:[\/:?#].*)?/,
        /\.(?:env|gitignore|npmrc|bashrc|zshrc|htaccess)(?:\.\w+)*/,
        /\$[A-Z_]{2,}/,
        // userName or userID, but not a slipped shift key ("helLo") or iPhone.
        /[a-z]{2,}(?:[A-Z][a-z]{2,})*(?:[A-Z][a-z]{2,}|[A-Z]{2,})\d*/,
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

    /// "-i think", "--it was late" and "@noon" use these marks as punctuation,
    /// so an answer without them isn't a loss.
    private static func mayBePunctuation(_ item: String) -> Bool {
        item.first.map { "-@#".contains($0) } ?? false
    }

    private static func isChangedForm(_ word: String, of item: String) -> Bool {
        if word == item { return true }
        if mayBePunctuation(item), word.first != item.first, !(item.first == "-" && "–—".contains(word.first ?? " ")) { return false }
        let found = letters(of: word), target = letters(of: item)
        // A short item is close to too many ordinary words.
        guard target.count >= 4 else { return found == target }
        let allowed = target.count / 3
        return abs(found.count - target.count) <= allowed && BigPolish.editDistance(found, target) <= allowed
    }

    /// whatsApp as WhatsApp: a name given its capital.
    private static func isCapitalized(_ word: String, from item: String) -> Bool {
        item.allSatisfy(\.isLetter) && word == item.prefix(1).uppercased() + item.dropFirst()
    }

    /// Two or three words of the answer that together have the item's letters, give or take one.
    private static func splitForm(of item: String, among words: ArraySlice<Word>, in output: String) -> Range<String.Index>? {
        let target = letters(of: item)
        guard target.count >= 6 else { return nil }
        for start in words.indices {
            for end in (start + 1)..<(start + 3) where end < words.endIndex {
                let range = words[start].range.lowerBound..<words[end].range.upperBound
                let found = letters(of: String(output[range]))
                if abs(found.count - target.count) <= 1, BigPolish.editDistance(found, target) <= 1 { return range }
            }
        }
        return nil
    }

    /// Which word of the answer each typed word became, by the cheapest
    /// alignment of the two texts; nil for a word that was dropped. Order tells
    /// "budget.xlsx not budjet.xlsx" apart when both come back the same.
    private static func align(_ typed: [Word], with answered: [Word]) -> [Int?] {
        let gap = 2, unrelated = 3, changed = 1
        let typedLetters = typed.map { letters(of: $0.text) }, answeredLetters = answered.map { letters(of: $0.text) }
        let code = typed.map { isCode($0.text) }
        func cost(_ row: Int, _ column: Int) -> Int {
            if typed[row].text == answered[column].text { return 0 }
            if code[row] { return isChangedForm(answered[column].text, of: typed[row].text) ? changed : unrelated }
            return typedLetters[row] == answeredLetters[column] ? 0 : unrelated
        }
        var costs = Array(repeating: Array(repeating: 0, count: answered.count + 1), count: typed.count + 1)
        var pairCosts = Array(repeating: Array(repeating: 0, count: answered.count), count: typed.count)
        for column in 0...answered.count { costs[0][column] = column * gap }
        for row in typed.indices {
            costs[row + 1][0] = (row + 1) * gap
            for column in answered.indices {
                pairCosts[row][column] = cost(row, column)
                costs[row + 1][column + 1] = min(costs[row][column] + pairCosts[row][column],
                                                 min(costs[row][column + 1], costs[row + 1][column]) + gap)
            }
        }
        var places = [Int?](repeating: nil, count: typed.count)
        var row = typed.count, column = answered.count
        while row > 0, column > 0 {
            let pairCost = pairCosts[row - 1][column - 1]
            if costs[row][column] == costs[row - 1][column - 1] + pairCost {
                if pairCost != unrelated { places[row - 1] = column - 1 }
                row -= 1
                column -= 1
            } else if costs[row][column] == costs[row - 1][column] + gap {
                row -= 1
            } else {
                column -= 1
            }
        }
        return places
    }

    // MARK: Numbers

    /// Checks numbers of three digits or more by value, so 1200 may become 1,200
    /// and 4155550188 (415) 555-0188. Shorter ones may well be spelled out.
    private static func restoreNumbers(from input: String, in output: String) -> String? {
        let typed = numbers(in: input), answered = numbers(in: output)
        var unclaimed = answered.flatMap(\.parts)
        var missing: [Int] = []
        for (index, number) in typed.enumerated() {
            let parts = number.parts.filter { digits(of: $0).count >= 3 }
            guard !parts.isEmpty else { continue }
            var left = unclaimed
            let allFound = parts.allSatisfy { part in
                left.firstIndex { isSame($0, part) }.map { left.remove(at: $0) } != nil
            }
            if allFound {
                unclaimed = left
            } else if let match = answered.first(where: { isSame($0.value, number.value) && $0.parts.allSatisfy(unclaimed.contains) }) {
                for part in match.parts {
                    if let claimed = unclaimed.firstIndex(of: part) { unclaimed.remove(at: claimed) }
                }
            } else {
                missing.append(index)
            }
        }
        var output = output
        for index in missing.reversed() {
            let number = typed[index]
            // Only the number in the same place, when no number was added or dropped, can be this one.
            if typed.count == answered.count, typed[index].parts.count == answered[index].parts.count,
               BigPolish.editDistance(answered[index].value, number.value) <= max(1, number.value.count / 3) {
                output.replaceSubrange(answered[index].range, with: input[number.range])
            } else if !(number.value.hasSuffix("00") && spelledAmounts(in: output) > spelledAmounts(in: input)) {
                return nil
            }
        }
        return output
    }

    private struct Number {
        let value: String
        let parts: [String]
        let range: Range<String.Index>
    }

    /// Numbers, with neighbouring ones read as one ("415 555 0188").
    private static func numbers(in text: String) -> [Number] {
        var runs: [[Word]] = []
        var follows = false
        for word in words(in: text) {
            // A few letters may follow: 10:30am, 21st, 350ml.
            let isNumber = word.text.contains(where: \.isNumber) && word.text.wholeMatch(of: /[^\p{L}]*\p{L}{0,3}/) != nil && !isCode(word.text)
            if isNumber, follows { runs[runs.count - 1].append(word) } else if isNumber { runs.append([word]) }
            follows = isNumber
        }
        return runs.map { run in
            var start = run[0].range.lowerBound
            let end = run[run.count - 1].range.upperBound
            // The word leaves out its bracket: "(415) 555-0188".
            if text[start..<end].contains(")"), start > text.startIndex, text[text.index(before: start)] == "(" { start = text.index(before: start) }
            let parts = run.map { value(of: $0.text) }
            return Number(value: parts.count == 1 ? parts[0] : digits(of: parts.joined()), parts: parts, range: start..<end)
        }
    }

    /// The digits, with a decimal point or the colon of a time if there is one;
    /// $10.00 and 10:00 are both 10.
    private static func value(of word: String) -> String {
        let marks = word.filter { $0.isNumber || $0 == "." || $0 == ":" }.trimmingCharacters(in: .punctuationCharacters)
        if marks.hasSuffix(".00") || marks.hasSuffix(":00") { return digits(of: String(marks.dropLast(3))) }
        return marks.filter { !$0.isNumber }.count == 1 ? marks : digits(of: marks)
    }

    /// The same number; a time may be typed 6:17, 6.17 or 617.
    private static func isSame(_ first: String, _ second: String) -> Bool {
        first == second || (first.contains(":") || second.contains(":")) && digits(of: first) == digits(of: second)
    }

    private static func digits(of text: String) -> String {
        text.filter(\.isNumber)
    }

    private static func spelledAmounts(in text: String) -> Int {
        text.lowercased().matches(of: /\b(?:hundred|thousand|million|billion)/).count
    }

    // MARK: Words

    private struct Word {
        let text: String
        let range: Range<String.Index>
    }

    /// The words, without the punctuation around them. A dash without spaces separates two.
    private static func words(in text: String) -> [Word] {
        text.matches(of: /[^\s—]+/).compactMap { match in
            var start = match.range.lowerBound, end = match.range.upperBound
            while start < end, "([{<\"'“‘`*".contains(text[start]) { start = text.index(after: start) }
            while start < end {
                let last = text.index(before: end)
                if text[start..<end].hasSuffix("()") { break }
                guard ".,;:!?)]}>\"'”’`*…".contains(text[last]) else { break }
                end = last
            }
            return start < end ? Word(text: String(text[start..<end]), range: start..<end) : nil
        }
    }

    private static func letters(of word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
