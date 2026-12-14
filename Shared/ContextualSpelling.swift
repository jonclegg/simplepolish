import Foundation

extension SpellingEngine {
    static let irregularPossessives: Set<String> = ["childrens", "mens", "womens"]

    // Run on prose only, after the literal masker. Don't normalize indentation,
    // columns, decimals, version numbers or arbitrary dotted identifiers.
    static func repairProseSpacing(_ text: String) -> String {
        var prose = text
        for (pattern, replacement) in spacingRules {
            prose = pattern.stringByReplacingMatches(in: prose, range: NSRange(prose.startIndex..., in: prose),
                                                     withTemplate: replacement)
        }
        return prose
    }

    private static let spacingRules: [(NSRegularExpression, String)] = [
        (#"(?<=[a-z]) {2}(?=[a-z])"#, " "),
        (#"(?<=[A-Za-z]) +(?=[?!](?:\s|$))"#, ""),
        (#"(?i)\b(hello|hi|hey|yes|no|okay|thanks|sorry),(?=[a-z])"#, "$1, "),
        (#"\b([A-Za-z]{2,}),(?=(?:i|we|you|they|he|she|it|the|that|this|please|thanks|but|and|so|can|do|did|what|where|how|when|why)\b)"#, "$1, "),
        (#"(?<![./@])\b([a-z]{3,})([.!?])(?=(?:I|We|They|He|She|It|You|The|That|This|Please|Can|Do|Did|What|Where|How|When|Why)(?:[' ?!]|$))"#, "$1$2 "),
        (#"\b([Aa]t|[Bb]y|[Ff]or|[Uu]ntil|[Aa]fter|[Bb]efore)(?=(?:[01]?\d|2[0-3]):[0-5]\d\b)"#, "$1 "),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func doubledConsonant(in word: String) -> String? {
        guard word.count >= 5, word.hasSuffix("ed") || word.hasSuffix("ing") else { return nil }
        let endingSize = word.hasSuffix("ed") ? 2 : 3
        let stem = word.dropLast(endingSize)
        guard let last = stem.last, "bdgklmnprst".contains(last),
              let vowel = stem.dropLast().last, "aeiou".contains(vowel) else { return nil }
        return String(stem) + String(last) + word.suffix(endingSize)
    }

    /// Reward familiar typing errors independently of how often a word
    /// occurs in prose. A rare word can be a much closer match than a
    /// frequent one. Only the letters that changed enter this model.
    static func channelEvidence(from source: String, to target: String) -> Double {
        let start = source.commonPrefix(with: target).count
        var removed = source.dropFirst(start)
        var added = target.dropFirst(start)
        while let last = removed.last, last == added.last {
            removed.removeLast()
            added.removeLast()
        }
        guard removed.count <= 3, added.count <= 3 else { return 0 }
        let observations = spellingEdits["\(removed)>\(added)", default: 0]
        // A deletion can match many shorter dictionary entries, whereas
        // a swap identifies the precise two letters the writer supplied.
        let maximum = added.isEmpty ? 1.0 : 3.5
        return min(maximum, log1p(Double(observations)))
    }

    /// Consider a missing apostrophe only with a singular determiner or
    /// a relationship noun. Don't turn a plural subject into a possessive.
    func singularPossessive(_ word: String, before prefix: String, after suffix: String) -> String? {
        guard word.count >= 4, word.hasSuffix("s"), !word.hasSuffix("ss"),
              suffix.first == " ", suffix.dropFirst().first?.isLowercase == true else { return nil }
        let stem = String(word.dropLast())
        if ["today", "tonight", "yesterday", "tomorrow"].contains(stem) { return stem + "'s" }
        guard isCommonWord(stem),
              let previous = prefix.split(whereSeparator: \.isWhitespace).last?.lowercased() else { return nil }
        if ["a", "an"].contains(previous) { return stem + "'s" }
        if ["my", "our", "your", "her", "his", "their", "the"].contains(previous),
           suffix.range(of: #"^ (?:been|name|office|number|address|appointment)\b"#, options: .regularExpression) != nil {
            return stem + "'s"
        }
        let modifiers = ["little", "older", "younger", "only", "oldest", "youngest", "best", "big"]
        let determiner = modifiers.contains(previous)
            ? prefix.split(whereSeparator: \.isWhitespace).dropLast().last?.lowercased() : previous
        guard let determiner, ["my", "your", "our", "their", "her", "his", "the"].contains(determiner),
              Self.relationships.contains(stem) else { return nil }
        return stem + "'s"
    }

    private static let relationships: Set<String> = [
        "dad", "mom", "mum", "mother", "father", "brother", "sister", "son", "daughter",
        "wife", "husband", "aunt", "uncle", "cousin", "friend", "partner", "grandma", "grandpa",
    ]

    func countedPlural(_ word: String, before prefix: String, after suffix: String) -> String? {
        guard word.hasSuffix("'s"), word.count > 4, !suffix.hasPrefix(" '") else { return nil }
        let stem = String(word.dropLast(2))
        let plural = stem + "s"
        guard isCommonWord(stem), isCommonWord(plural),
              prefix.range(of: #"\b(?:[2-9]|\d{2,}|two|three|four|five|six|seven|eight|nine|ten|many|several|some|both)(?: [a-z]+)? $"#,
                           options: [.caseInsensitive, .regularExpression]) != nil else { return nil }
        return plural
    }

    /// Real words don't show up in Apple's misspelling results. Look for
    /// sound-alikes, adjacent keys, a dropped key or two swapped letters.
    func contextualAlternatives(for word: String) -> [String] {
        var sounds = Self.soundAlikes[word] ?? []
        if let doubled = Self.doubledConsonant(in: word), isCommonWord(doubled) { sounds.append(doubled) }
        guard (4...12).contains(word.count), isCommonWord(word) else { return sounds }
        var letters = Array(word)
        var results = Set(sounds)
        if zipfFrequency(word) < 5, !word.hasSuffix("s") {
            results.formUnion(similarSoundingWords(word))
        }
        func include(_ candidate: String) {
            if zipfFrequency(candidate) >= 3.6, isCommonWord(candidate) {
                results.insert(candidate)
            }
        }
        for index in letters.indices {
            let original = letters[index]
            for key in Self.adjacentKeys[original, default: []] {
                letters[index] = key
                include(String(letters))
            }
            letters[index] = original
            if index == 0 || index == letters.count - 1 { continue }
            include(String(letters[..<index] + letters[(index + 1)...]))
            if "wcptgs".contains(letters[index - 1]) {
                include(String(letters[..<index]) + "h" + String(letters[index...]))
            }
            if original != letters[index + 1] {
                letters.swapAt(index, index + 1)
                include(String(letters))
                letters.swapAt(index, index + 1)
            }
        }
        return results.sorted()
    }

    static func soundPair(_ first: String, _ second: String) -> Bool {
        soundAlikes[first]?.contains(second) == true
    }

    /// Compare the sound of a misspelling against alternatives independently
    /// from its distance on a keyboard. Only used on flagged spellings.
    static func speechKey(_ word: String) -> String {
        var normalized = word
        for (pattern, replacement) in [
            ("ough", "uf"), ("tion", "shun"), ("tien", "shun"), ("ch", "k"), ("eipt", "eet"),
            ("qu", "k"), ("ck", "k"), ("th", "f"), ("wh", "w"),
        ] {
            normalized = normalized.replacingOccurrences(of: pattern, with: replacement)
        }
        return phoneticKey(normalized).filter { $0 != "W" && $0 != "Y" }
    }

    static func soundsSimilar(_ original: String, _ candidate: String) -> Bool {
        guard original.count >= 5, candidate.count >= 4,
              abs(original.count - candidate.count) <= 3 else { return false }
        let source = speechKey(original)
        let target = speechKey(candidate)
        if source.count >= 3, source == target { return true }
        if source.count == 2, source == target, original.hasSuffix("e"),
           original.dropLast().last == candidate.last {
            return true
        }
        if source.count >= 5, source.sorted() == target.sorted(),
           editDistanceWithin(source, target, limit: 2) { return true }
        return source.count >= 3 && original.first == candidate.first &&
            original.last == candidate.last && editDistanceWithin(source, target, limit: 1)
    }

    /// Whether a word the sentence predicts is near enough to a misspelling
    /// to be what the writer meant: one slip away, or about two when it has
    /// the same consonant sounds ("wate" for "wait"). Anything looser rewrites
    /// unfamiliar real words such as "braai" and "prepone".
    static func isCloseSpelling(_ original: String, _ candidate: String) -> Bool {
        guard let first = original.first, let start = candidate.first,
              first == start || qwertySubstitutionCost(first, start) < 0.5 else { return false }
        let distance = qwertyDamerauDistance(original, candidate, maxCost: 2.7)
        if distance <= 1 { return true }
        return distance <= (original.count >= 7 ? 2.7 : 1.8) && phoneticKey(original) == phoneticKey(candidate)
    }

    private static let adjacentKeys: [Character: [Character]] = {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        return Dictionary(uniqueKeysWithValues: alphabet.map { letter in
            (letter, alphabet.filter { $0 != letter && qwertySubstitutionCost(letter, $0) < 0.5 })
        })
    }()

    private static let soundAlikes: [String: [String]] = {
        var result: [String: [String]] = [:]
        for line in soundGroups.split(separator: "\n") {
            let group = line.split(separator: " ").map(String.init)
            for word in group {
                result[word, default: []] += group.filter { $0 != word }
            }
        }
        return result
    }()
}
