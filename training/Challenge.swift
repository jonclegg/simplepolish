import Foundation

/// Safety constraints on a single spoken revision. Never discard a clause,
/// an unmatched name, a unit, a negation or a general "actually" aside.
enum Revision {
    private static let counts: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty",
    ]
    private static let categories: [Set<String>] = [
        ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"],
        ["january", "february", "march", "april", "may", "june", "july", "august", "september",
         "october", "november", "december"],
        counts,
        ["red", "orange", "yellow", "green", "blue", "purple", "pink", "white", "black",
         "grey", "gray", "brown", "violet", "gold", "silver"],
        ["left", "right"],
        ["first", "second", "third", "fourth", "fifth", "sixth"],
    ]
    private static let cues = [
        ["no", ",", "i", "mean"], ["no", "i", "mean"], ["no", "wait"], ["i", "mean"], ["sorry"], ["actually"],
    ]

    private static func completeValues(_ words: [String], first: Int, second: Int) -> Bool {
        if first > 1, words[first - 1] == ",", words[first - 2].last?.isNumber == true { return false }
        if second + 2 < words.count, words[second + 1] == ",", words[second + 2].first?.isNumber == true { return false }
        let neighbors = [words[first - 1]] + words.dropFirst(second + 1).prefix(1)
        if neighbors.contains(where: { $0.first?.isNumber == true || counts.contains($0.lowercased()) }) {
            return false
        }
        if first > 1 && words[first - 1].first?.isUppercase == true { return false }
        if second + 1 < words.count && words[second + 1].first?.isUppercase == true { return false }
        return true
    }

    static func range(in words: [String], scores: [Intent.Score], moreTextFollows: Bool) -> Range<Int>? {
        let lower = words.map { $0.lowercased() }
        for index in words.indices.dropFirst() where scores[index].restart > 0 {
            var start = index + 1
            guard start < words.count else { continue }
            if words[start] == "," { start += 1 }
            guard let cue = cues.first(where: { lower[start...].starts(with: $0) }) else { continue }
            var end = start + cue.count
            if end < words.count && words[end] == "," { end += 1 }
            if moreTextFollows && end + 2 >= words.count { continue }
            guard end < words.count, lower[index] != lower[end],
                  completeValues(words, first: index, second: end) else { continue }
            let first = lower[index]
            let second = lower[end]
            let numeric = [first, second].allSatisfy { $0.count <= 4 && $0.allSatisfy(\.isNumber) }
            let sameCategory = categories.contains { $0.contains(first) && $0.contains(second) }
            let names = [words[index], words[end]].allSatisfy {
                $0.count > 1 && $0.first?.isUppercase == true && $0.dropFirst().allSatisfy(\.isLowercase)
            }
            if names && !sameCategory {
                guard cue != ["actually"], ["to", "for", "with", "from", "call", "tell", "ask",
                    "email", "contact", "text", "invite", "meet", "see", "message"].contains(lower[index - 1])
                    else { continue }
            }
            if cue == ["actually"] && start == index + 1 { continue }
            if ["by", "say", "said", "write", "wrote", "mean"].contains(lower[index - 1]) { continue }
            if numeric || sameCategory || names { return index..<end }
        }
        return nil
    }
}

extension Intent {
    private static let personalVerbs: Set<String> = [
        "ask", "asked", "call", "called", "tell", "told", "invite", "invited", "email", "text", "meet", "met",
    ]
    private static let functionWords: Set<String> = [
        "the", "and", "for", "from", "you", "her", "him", "his", "our", "she", "them", "they", "their",
        "its", "that", "this", "those", "these", "what", "who", "when", "where", "why", "not", "but",
    ]

    private func canCapitalize(_ word: String, after previous: String, score: Score,
                               runner: EditTaggerRunner) -> Bool {
        // A direct address is stronger evidence than a general preposition.
        // Use high confidence elsewhere: many names double as ordinary nouns.
        let threshold: Float = Self.personalVerbs.contains(previous.lowercased()) ? 1 : 4
        guard word.count >= 3, word.utf8.allSatisfy({ (97...122).contains($0) }),
              score.name > threshold, score.preserve > -5, !Self.functionWords.contains(word),
              !["the", "a", "an", "my", "your", "his", "her", "its", "their", "our", "this", "that",
                "it", "be", "been", "being", ","]
                .contains(previous.lowercased()),
              SpellingEngine.missingApostropheContractions[word] == nil else { return false }
        return runner.tokenizer.encodeCandidate(word.capitalized).count == 1
    }

    private func ranges(of words: [String], in text: String) throws -> [NSRange] {
        let original = text as NSString
        var offset = 0
        var ranges = [NSRange]()
        for word in words {
            let range = original.range(of: word, options: .literal,
                                       range: NSRange(location: offset, length: original.length - offset))
            guard range.location != NSNotFound else { throw Failure.unsupportedExample }
            ranges.append(range)
            offset = NSMaxRange(range)
        }
        return ranges
    }

    func clean(_ text: String, runner: EditTaggerRunner) async throws -> String {
        try await CleanupModel.cleanCore(text, layout: .keepTheWriters, tokenizer: runner.tokenizer) { chunk, moreTextFollows in
            try await cleanChunk(chunk, moreTextFollows: moreTextFollows, runner: runner)
        }
    }

    private func cleanChunk(_ normalized: String, moreTextFollows: Bool, runner: EditTaggerRunner) async throws -> String {
        let words = RoBERTaTokenizer.tokenizeGECToRLine(normalized)
        let predictions = try scores(words, runner: runner)
        let revision = Revision.range(in: words, scores: predictions, moreTextFollows: moreTextFollows)
        let modified = NSMutableString(string: normalized)
        let ranges = try ranges(of: words, in: normalized)
        for index in words.indices.reversed() {
            let word = words[index]
            if let revision, revision.contains(index) {
                if revision.lowerBound == index {
                    modified.deleteCharacters(in: NSRange(location: ranges[index].location,
                        length: ranges[revision.upperBound].location - ranges[index].location))
                }
                continue
            }
            guard index > 0, canCapitalize(word, after: words[index - 1], score: predictions[index],
                                          runner: runner) else { continue }
            modified.replaceCharacters(in: ranges[index], with: word.capitalized)
        }
        let result = try await CleanupModel.cleanChunk(modified as String, runner: runner)
        let retained = words.indices.filter { !(revision?.contains($0) ?? false) }
        return try preservingWords(in: result, originals: retained.map { words[$0] },
                                   scores: retained.map { predictions[$0] }, runner: runner)
    }

    private func preservingWords(in result: String, originals: [String], scores: [Score],
                                 runner: EditTaggerRunner) throws -> String {
        let cleaned = RoBERTaTokenizer.tokenizeGECToRLine(result)
        let ranges = try ranges(of: cleaned, in: result)
        let output = NSMutableString(string: result)
        let words = originals.map { $0.lowercased() }
        let after = cleaned.map { $0.lowercased() }
        let changes = after.difference(from: words)
        let removed = Set(changes.removals.compactMap { change -> Int? in
            if case let .remove(offset, _, _) = change { return offset }
            return nil
        })
        let inserted = Set(changes.insertions.compactMap { change -> Int? in
            if case let .insert(offset, _, _) = change { return offset }
            return nil
        })
        // Only undo one-to-one substitutions. An insertion elsewhere (such
        // as a comma) must not shift the veto to a different word.
        var old = 0
        var new = 0
        var replacements = [Int: String]()
        while old < words.count && new < after.count {
            let oldStart = old
            let newStart = new
            while removed.contains(old) { old += 1 }
            while inserted.contains(new) { new += 1 }
            defer { old += 1; new += 1 }
            let sources = (oldStart..<old).filter { words[$0].contains(where: \.isLetter) }
            let destinations = (newStart..<new).filter { after[$0].contains(where: \.isLetter) }
            guard let index = sources.first, let target = destinations.first,
                  sources.count == destinations.count, scores[index].preserve > 0 else { continue }
            let word = words[index]
            guard word.count > 2, originals[index].allSatisfy(\.isLowercase) else { continue }
            if after[target] == word + "s" {
                if sources.count == 2 && words[sources[1]] == "is" && after[destinations[1]] == "are" {
                    replacements[destinations[1]] = "is"
                } else if sources.count != 1 { continue }
                replacements[target] = word
            } else if sources.count == 1 && runner.spellingEngine.zipfFrequency(word) == 0,
                      word.sorted() != after[target].sorted(), scores[index].preserve > 2 {
                replacements[target] = word
            }
        }
        for (index, word) in replacements.sorted(by: { $0.key > $1.key }) {
            output.replaceCharacters(in: ranges[index], with: word)
        }
        return output as String
    }
}
