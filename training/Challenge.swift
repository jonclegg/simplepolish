import Foundation

/// Safety constraints on a single spoken revision. Never discard a clause,
/// an unmatched name, a unit, a negation or a general "actually" aside.
enum Revision {
    private static let categories: [Set<String>] = [
        ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"],
        ["january", "february", "march", "april", "may", "june", "july", "august", "september",
         "october", "november", "december"],
        ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
         "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
         "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty"],
        ["red", "orange", "yellow", "green", "blue", "purple", "pink", "white", "black",
         "grey", "gray", "brown", "violet", "gold", "silver"],
        ["left", "right"],
        ["first", "second", "third", "fourth", "fifth", "sixth"],
    ]
    private static let cues = [
        ["no", ",", "i", "mean"], ["no", "i", "mean"], ["no", "wait"], ["i", "mean"], ["sorry"], ["actually"],
    ]

    static func range(in words: [String], scores: [Intent.Score]) -> Range<Int>? {
        let lower = words.map { $0.lowercased() }
        for index in words.indices.dropFirst() where scores[index].restart > 0 {
            var start = index + 1
            guard start < words.count else { continue }
            if words[start] == "," { start += 1 }
            guard let cue = cues.first(where: { lower[start...].starts(with: $0) }) else { continue }
            var end = start + cue.count
            if end < words.count && words[end] == "," { end += 1 }
            guard end < words.count, lower[index] != lower[end] else { continue }
            let first = lower[index]
            let second = lower[end]
            let numeric = [first, second].allSatisfy { $0.count <= 4 && $0.allSatisfy(\.isNumber) }
            let sameCategory = categories.contains { $0.contains(first) && $0.contains(second) }
            let names = [words[index], words[end]].allSatisfy {
                $0.count > 1 && $0.first?.isUppercase == true && $0.dropFirst().allSatisfy(\.isLowercase)
            }
            if numeric || sameCategory || names { return index..<end }
        }
        return nil
    }
}

extension Intent {
    func clean(_ text: String, runner: EditTaggerRunner) async throws -> String {
        let literals = PolishLiterals(text)
        let words = RoBERTaTokenizer.tokenizeGECToRLine(literals.masked)
        let predictions = try scores(words, runner: runner)
        let revision = Revision.range(in: words, scores: predictions)
        let original = literals.masked as NSString
        let modified = NSMutableString(string: literals.masked)
        var offset = 0
        var ranges = [NSRange]()
        for word in words {
            let range = original.range(of: word, range: NSRange(location: offset, length: original.length - offset))
            guard range.location != NSNotFound else { throw Failure.unsupportedExample }
            ranges.append(range)
            offset = NSMaxRange(range)
        }
        for index in words.indices.reversed() {
            let word = words[index]
            if let revision, revision.contains(index) {
                if revision.lowerBound == index {
                    modified.deleteCharacters(in: NSRange(location: ranges[index].location,
                        length: ranges[revision.upperBound].location - ranges[index].location))
                }
                continue
            }
            guard index > 0, predictions[index].name > 0, word.count >= 3,
                  word.utf8.allSatisfy({ (97...122).contains($0) }) else { continue }
            modified.replaceCharacters(in: ranges[index], with: word.capitalized)
        }
        let prepared = try literals.restored(in: modified as String)
        let result = try await CleanupModel.cleanCore(prepared, layout: .keepTheWriters, runner: runner)
        if revision != nil { return result }
        let cleaned = RoBERTaTokenizer.tokenizeGECToRLine(result)
        guard words.count == cleaned.count else { return result }
        for index in words.indices.dropFirst() where predictions[index].preserve > 0 {
            let word = words[index]
            guard word.count > 2, word.allSatisfy(\.isLowercase), cleaned[index].lowercased() != word else { continue }
            if cleaned[index].lowercased() == word + "s" || !runner.spellingEngine.isCommonWord(word) {
                return prepared
            }
        }
        return result
    }
}
