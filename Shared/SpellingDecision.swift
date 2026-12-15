import Foundation

/// Chooses the replacement for one word the model tagged `$SPELL` or Apple's
/// spell checker flagged, as `decide` in `scripts/training/combine.py` does.
/// The settings come from that script's tuning and ship in the model bundle
/// as `spelling_settings.json`.
struct SpellingDecision {
    struct Settings: Decodable {
        /// Multiplies how alike a candidate and the typed word are, from 0 to 1.
        let likeness: Double
        /// Added for Apple's first guess, and for any later one.
        let firstGuess: Double
        let otherGuess: Double
        /// Stands in for the model's score of a candidate longer than one vocabulary piece.
        let longWord: Double
        /// What the best candidate must reach, by who flagged the word.
        let barBoth: Double
        let barModel: Double
        let barApple: Double

        enum CodingKeys: String, CodingKey {
            case likeness
            case firstGuess = "first_guess"
            case otherGuess = "other_guess"
            case longWord = "long_word"
            case barBoth = "bar_both"
            case barModel = "bar_model"
            case barApple = "bar_apple"
        }
    }

    struct Candidate {
        let word: String
        /// The model's log-probability of the word here; nil when it is more than one vocabulary piece.
        let modelScore: Double?
        /// Its place among Apple's guesses, 0 for the first; nil when Apple didn't guess it.
        var appleRank: Int?
    }

    let typed: String
    let taggedByModel: Bool
    let flaggedByApple: Bool
    /// In the order they were found: the first of two equal scores wins.
    private(set) var candidates: [Candidate] = []

    init(typed: String, taggedByModel: Bool, flaggedByApple: Bool) {
        self.typed = typed
        self.taggedByModel = taggedByModel
        self.flaggedByApple = flaggedByApple
    }

    mutating func addModelWord(_ word: String, score: Double) {
        guard !candidates.contains(where: { $0.word == word }) else { return }
        candidates.append(Candidate(word: word, modelScore: score, appleRank: nil))
    }

    mutating func addAppleGuess(_ word: String, rank: Int, score: Double?) {
        if let index = candidates.firstIndex(where: { $0.word == word }) {
            candidates[index].appleRank = rank
        } else {
            candidates.append(Candidate(word: word, modelScore: score, appleRank: rank))
        }
    }

    func score(of candidate: Candidate, settings: Settings) -> Double {
        var score = candidate.modelScore ?? settings.longWord
        score += settings.likeness * Self.likeness(typed, candidate.word)
        if let rank = candidate.appleRank {
            score += rank == 0 ? settings.firstGuess : settings.otherGuess
        }
        return score
    }

    func bar(settings: Settings) -> Double {
        if taggedByModel && flaggedByApple { return settings.barBoth }
        return taggedByModel ? settings.barModel : settings.barApple
    }

    /// The word to write instead, capitalized like the typed one, or nil to leave it.
    func replacement(settings: Settings) -> String? {
        var best: (word: String, score: Double)?
        for candidate in candidates where candidate.word != typed {
            let score = score(of: candidate, settings: settings)
            if best == nil || score > best!.score { best = (candidate.word, score) }
        }
        guard let best, best.score >= bar(settings: settings) else { return nil }
        if typed.first?.isUppercase == true, best.word.first?.isLowercase == true {
            return best.word.prefix(1).uppercased() + best.word.dropFirst()
        }
        return best.word
    }

    /// Python's `difflib.SequenceMatcher(None, a.lower(), b.lower(), autojunk=False).ratio()`:
    /// twice the letters in common, found longest shared run first, over the letters in both.
    static func likeness(_ first: String, _ second: String) -> Double {
        let left = Array(first.lowercased().unicodeScalars)
        let right = Array(second.lowercased().unicodeScalars)
        guard !left.isEmpty || !right.isEmpty else { return 1 }
        let matched = sharedLetters(left[...], right[...])
        return 2 * Double(matched) / Double(left.count + right.count)
    }

    private static func sharedLetters(_ left: ArraySlice<Unicode.Scalar>, _ right: ArraySlice<Unicode.Scalar>) -> Int {
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        // The longest shared run; of several, the one starting earliest on the left, then on the right.
        var bestLeft = left.startIndex, bestRight = right.startIndex, bestLength = 0
        var previous = [Int](repeating: 0, count: right.count + 1)
        for leftIndex in left.indices {
            var current = [Int](repeating: 0, count: right.count + 1)
            for (offset, rightIndex) in right.indices.enumerated() where left[leftIndex] == right[rightIndex] {
                let length = previous[offset] + 1
                current[offset + 1] = length
                if length > bestLength {
                    bestLength = length
                    bestLeft = leftIndex - length + 1
                    bestRight = rightIndex - length + 1
                }
            }
            previous = current
        }
        guard bestLength > 0 else { return 0 }
        return bestLength
            + sharedLetters(left[..<bestLeft], right[..<bestRight])
            + sharedLetters(left[(bestLeft + bestLength)...], right[(bestRight + bestLength)...])
    }
}
