import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// The word knowledge the cleanup pipeline's rules share: Apple's on-device
/// spell-checker, keyboard-layout-weighted edit distance (QWERTY), phonetic
/// matching (simplified Double Metaphone), a compact modern English lexicon, and
/// general English confusable/homophone groups. `SpellingDecision` chooses
/// the replacement for a misspelled word.
///
/// Pure Swift, ~4 MB RAM when indexed, <2 ms per paragraph, shared by iPhone and Mac.
final class SpellingEngine: @unchecked Sendable {
    private struct IndexedWord {
        let word: String
        let letters: [UInt8]
        let letterMask: UInt32
        let frequency: Float
    }

    private let frequencies: [String: Float]
    private let candidateWords: Set<String>
    private let byPhonetic: [String: [String]]
    /// Every listed word made of letters, by its length: the words' letters end to end.
    private let lettersByLength: [Int: [UInt32]]
    private let indexedWordsByLength: [Int: [IndexedWord]]

    /// Loads a tab-separated `word\tzipf[\tis_candidate]` lexicon file.
    /// Every word's `zipf` protects modern English vocabulary (`normies`, `backend`, `debugging`,
    /// `codebase`, `lidar`) from false spelling flags, while `is_candidate=1` excludes proper-noun-only
    /// names (`markle`, `winslow`) from being suggested as typo replacements.
    init(lexiconURL: URL) throws {
        let content = try String(contentsOf: lexiconURL, encoding: .utf8)
        var freqs: [String: Float] = [:]
        var candidates = Set<String>()
        var phonetic: [String: [String]] = [:]
        var letters: [Int: [UInt32]] = [:]
        var indexed: [Int: [IndexedWord]] = [:]
        freqs.reserveCapacity(65_000)
        candidates.reserveCapacity(45_000)

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = rawLine.split(separator: "\t")
            guard parts.count >= 2, let zipf = Float(parts[1]) else { continue }
            let word = String(parts[0])
            let isCandidate = parts.count < 3 || parts[2] == "1"
            if freqs[word] == nil, word.isAllLetters {
                let scalars = word.unicodeScalars.map(\.value)
                letters[scalars.count, default: []].append(contentsOf: scalars)
                if zipf >= 2.4, let (letters, mask) = Self.asciiLettersAndMask(word) {
                    indexed[scalars.count, default: []].append(
                        IndexedWord(word: word, letters: letters, letterMask: mask, frequency: zipf)
                    )
                }
            }
            freqs[word] = zipf
            if isCandidate {
                candidates.insert(word)
                let code = Self.phoneticKey(word)
                if !code.isEmpty {
                    phonetic[code, default: []].append(word)
                }
            }
        }
        self.frequencies = freqs
        self.candidateWords = candidates
        self.byPhonetic = phonetic
        self.lettersByLength = letters
        self.indexedWordsByLength = indexed
    }

    func zipfFrequency(_ word: String) -> Float {
        frequencies[word.lowercased()] ?? 0
    }

    /// How common the list says a word is, or nil when it isn't listed.
    /// Contractions, possessives, and hyphenated compounds inherit frequency
    /// from their known parts so valid words aren't treated as out-of-vocabulary.
    func listedFrequency(_ lower: String) -> Double? {
        if let frequency = frequencies[lower] { return Double(frequency) }
        if Self.commonContractionSet.contains(lower) { return 5.5 }
        if lower.hasSuffix("'s"), lower.count >= 3,
           let stemFrequency = frequencies[String(lower.dropLast(2))] {
            return max(2.0, Double(stemFrequency) - 0.5)
        }
        if lower.contains("-") {
            let parts = lower.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            var lowest = Double.greatestFiniteMagnitude
            for part in parts {
                guard let partFrequency = frequencies[String(part)] else { return nil }
                lowest = min(lowest, Double(partFrequency))
            }
            return lowest
        }
        return nil
    }

    /// Listed words a letter or two from `lower`: taking out up to two
    /// letters of each (one, for a word of four letters or fewer) can leave
    /// the same letters. In code-point order.
    func nearbyWords(_ lower: String) -> [String] {
        let typed = lower.unicodeScalars.map(\.value)
        let typedRemovals = typed.count <= 4 ? 1 : 2
        var found: [String] = []
        var previous = [Int](repeating: 0, count: typed.count + 1)
        var current = previous
        for length in max(2, typed.count - typedRemovals)...(typed.count + 2) {
            guard let letters = lettersByLength[length] else { continue }
            let removals = length <= 4 ? 1 : 2
            // Both must keep at least this many letters, in the same order.
            let shared = max(typed.count - typedRemovals, length - removals)
            guard shared <= min(typed.count, length) else { continue }
            for start in stride(from: 0, to: letters.count, by: length) {
                for index in previous.indices { previous[index] = 0 }
                for offset in 0..<length {
                    let letter = letters[start + offset]
                    current[0] = 0
                    for position in 0..<typed.count {
                        current[position + 1] = typed[position] == letter ? previous[position] + 1
                            : max(previous[position + 1], current[position])
                    }
                    swap(&previous, &current)
                }
                guard previous[typed.count] >= shared else { continue }
                let word = String(String.UnicodeScalarView(letters[start..<(start + length)].compactMap(Unicode.Scalar.init)))
                if word != lower { found.append(word) }
            }
        }
        // The order Python's sorted() gives: by code point.
        return found.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
    }

    /// Additional candidates for badly misspelled words that `nearbyWords` misses:
    /// words close on a QWERTY keyboard (three or more adjacent-key slips), longer
    /// words sharing a four-letter start, and words with the same consonant sound.
    func keyboardAndPhoneticCandidates(for lower: String) -> [String] {
        guard lower.count >= 4, let (typedLetters, typedMask) = Self.asciiLettersAndMask(lower) else { return [] }
        let nearMask = Self.keyboardNeighborhoodMask(for: typedMask, table: Self.qwertyNearMasks)
        let midMask = Self.keyboardNeighborhoodMask(for: typedMask, table: Self.qwertyMidMasks)
        var scored: [String: (distance: Double, frequency: Float)] = [:]
        let count = typedLetters.count
        var rowTwo = [Double](repeating: 0, count: count + 4)
        var rowOne = [Double](repeating: 0, count: count + 4)
        var rowCurrent = [Double](repeating: 0, count: count + 4)

        for length in max(3, count - 2)...(count + 2) {
            guard let entries = indexedWordsByLength[length] else { continue }
            for entry in entries {
                if (entry.letterMask & ~midMask).nonzeroBitCount > 2 { continue }
                if (entry.letterMask & ~nearMask).nonzeroBitCount > 3 { continue }
                if entry.word == lower { continue }
                let distance = Self.fastAsciiQwertyDistance(
                    typedLetters, entry.letters, maxCost: 2.55,
                    rowTwo: &rowTwo, rowOne: &rowOne, rowCurrent: &rowCurrent
                )
                if distance <= 2.55 {
                    scored[entry.word] = (distance, entry.frequency)
                }
            }
        }

        if count >= 6 {
            let prefixFour = String(lower.prefix(4))
            for length in max(4, count - 5)...(count + 4) {
                guard let entries = indexedWordsByLength[length] else { continue }
                for entry in entries where entry.word != lower && scored[entry.word] == nil && entry.word.hasPrefix(prefixFour) {
                    guard SpellingDecision.likeness(lower, entry.word) >= 0.70 else { continue }
                    let distance = Self.qwertyDamerauDistance(lower, entry.word, maxCost: 5.0)
                    scored[entry.word] = (distance, entry.frequency)
                }
            }
        }

        let phonetic = Self.phoneticKey(lower)
        if phonetic.count >= 2, let soundMatches = byPhonetic[phonetic] {
            for word in soundMatches where word != lower && scored[word] == nil && abs(word.count - count) <= 3 {
                guard SpellingDecision.likeness(lower, word) >= 0.55 else { continue }
                let distance = Self.qwertyDamerauDistance(lower, word, maxCost: 5.0)
                scored[word] = (distance, zipfFrequency(word))
            }
        }

        return scored.sorted { left, right in
            if left.value.distance != right.value.distance { return left.value.distance < right.value.distance }
            if left.value.frequency != right.value.frequency { return left.value.frequency > right.value.frequency }
            return left.key < right.key
        }.prefix(24).map(\.key)
    }

    private static let commonContractions: [String] = [
        "didn't", "haven't", "wouldn't", "couldn't", "wasn't", "weren't", "doesn't", "don't",
        "can't", "won't", "isn't", "aren't", "hasn't", "hadn't", "shouldn't", "mustn't",
        "you'll", "you're", "you've", "you'd", "we're", "we've", "we'll", "we'd",
        "they're", "they've", "they'll", "they'd", "he's", "she's", "it's",
        "that's", "there's", "what's", "who's", "let's", "I'm", "I've", "I'll", "I'd",
    ]
    private static let commonContractionSet: Set<String> = Set(commonContractions.map { $0.lowercased() })

    /// Cheap syntactic gate for tokens worth spell-checking when the model raises a soft spell signal.
    static func isSpellCheckableToken(_ token: String) -> Bool {
        if token.isAllLetters { return true }
        if token.contains("-") {
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count >= 2 && parts.allSatisfy({ !$0.isEmpty && String($0).isAllLetters }) { return true }
        }
        if token.contains("'") {
            let parts = token.split(separator: "'", omittingEmptySubsequences: false)
            if parts.count >= 2 && parts.allSatisfy({ !$0.isEmpty && String($0).isAllLetters }) { return true }
        }
        let lower = token.lowercased()
        guard (4...16).contains(lower.count) else { return false }
        let scalars = Array(lower.unicodeScalars)
        let digitPositions = scalars.indices.filter { (48...57).contains(scalars[$0].value) }
        guard digitPositions.count == 1 else { return false }
        let digitIndex = digitPositions[0]
        return scalars.indices.allSatisfy { $0 == digitIndex || (97...122).contains(scalars[$0].value) }
    }

    /// Nearby words for a single-digit phone slip inside a word ("Dayn3" -> "Dayne", "Portl5" -> "Portland").
    func digitSlipCandidates(for lower: String) -> [String] {
        guard (4...16).contains(lower.count) else { return [] }
        let scalars = Array(lower.unicodeScalars)
        let digitPositions = scalars.indices.filter { (48...57).contains(scalars[$0].value) }
        guard digitPositions.count == 1 else { return [] }
        let digitIndex = digitPositions[0]
        guard scalars.indices.allSatisfy({ $0 == digitIndex || (97...122).contains(scalars[$0].value) }) else { return [] }
        let digit = scalars[digitIndex].value
        let replacements: [String] = switch digit {
        case 49: ["q", ""]        // 1
        case 50: ["q", "w", ""]   // 2
        case 51: ["w", "e", ""]   // 3
        case 52: ["e", "r", ""]   // 4
        case 53: ["r", "t", ""]   // 5
        case 54: ["t", "y", ""]   // 6
        case 55: ["y", "u", ""]   // 7
        case 56: ["u", "i", ""]   // 8
        case 57: ["i", "o", ""]   // 9
        case 48: ["o", "p", ""]   // 0
        default: [""]
        }
        let prefix = String(String.UnicodeScalarView(scalars[..<digitIndex]))
        let suffix = String(String.UnicodeScalarView(scalars[(digitIndex + 1)...]))
        let probes = replacements.map { prefix + $0 + suffix }
        var found: [String] = []
        var seen = Set<String>()
        // Collect exact 1-key lexicon replacements first so fuzzy neighbors cannot crowd them out.
        for probe in probes where frequencies[probe] != nil && seen.insert(probe).inserted {
            found.append(probe)
        }
        for probe in probes {
            for word in keyboardAndPhoneticCandidates(for: probe) where seen.insert(word).inserted {
                found.append(word)
                if found.count >= 12 { return found }
            }
        }
        return Array(found.prefix(12))
    }

    /// Common contractions close on a QWERTY keyboard to a badly mistyped word ("dont't", "hantent").
    func nearbyContractions(for lower: String) -> [String] {
        guard (4...12).contains(lower.count) else { return [] }
        var matches: [(word: String, distance: Double)] = []
        for contraction in Self.commonContractions {
            let candidate = contraction.lowercased()
            if candidate == lower { continue }
            let distance = Self.qwertyDamerauDistance(lower, candidate, maxCost: 2.55)
            if distance <= 2.55 {
                matches.append((contraction, distance))
            }
        }
        return matches.sorted { ($0.distance, $0.word) < ($1.distance, $1.word) }.prefix(4).map(\.word)
    }

    private static let qwertyAsciiCosts: [Double] = {
        var costs = [Double](repeating: 1.0, count: 26 * 26)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        for (firstIndex, first) in alphabet.enumerated() {
            for (secondIndex, second) in alphabet.enumerated() {
                costs[firstIndex * 26 + secondIndex] = qwertySubstitutionCost(first, second)
            }
        }
        return costs
    }()

    private static let qwertyNearMasks: [UInt32] = buildNeighborMasks(maximumCost: 0.35)
    private static let qwertyMidMasks: [UInt32] = buildNeighborMasks(maximumCost: 0.70)

    private static func buildNeighborMasks(maximumCost: Double) -> [UInt32] {
        var masks = [UInt32](repeating: 0, count: 26)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        for (firstIndex, first) in alphabet.enumerated() {
            var mask: UInt32 = 1 << firstIndex
            for (secondIndex, second) in alphabet.enumerated() {
                if qwertySubstitutionCost(first, second) <= maximumCost {
                    mask |= (1 << secondIndex)
                }
            }
            masks[firstIndex] = mask
        }
        return masks
    }

    private static func asciiLettersAndMask(_ word: String) -> ([UInt8], UInt32)? {
        var letters: [UInt8] = []
        letters.reserveCapacity(word.utf8.count)
        var mask: UInt32 = 0
        for byte in word.utf8 {
            guard byte >= 97 && byte <= 122 else { return nil }
            let index = byte - 97
            letters.append(index)
            mask |= (1 << UInt32(index))
        }
        return (letters, mask)
    }

    private static func keyboardNeighborhoodMask(for letterMask: UInt32, table: [UInt32]) -> UInt32 {
        var allowed: UInt32 = 0
        var bits = letterMask
        while bits != 0 {
            let index = bits.trailingZeroBitCount
            allowed |= table[index]
            bits &= bits - 1
        }
        return allowed
    }

    private static func fastAsciiQwertyDistance(
        _ source: [UInt8], _ target: [UInt8], maxCost: Double,
        rowTwo: inout [Double], rowOne: inout [Double], rowCurrent: inout [Double]
    ) -> Double {
        let countA = source.count
        let countB = target.count
        if countB + 1 > rowCurrent.count {
            rowTwo = [Double](repeating: 0, count: countB + 1)
            rowOne = [Double](repeating: 0, count: countB + 1)
            rowCurrent = [Double](repeating: 0, count: countB + 1)
        }
        for j in 0...countB { rowOne[j] = Double(j) * 0.90 }
        let costs = qwertyAsciiCosts
        for i in 1...countA {
            rowCurrent[0] = Double(i) * 0.85
            var rowMin = rowCurrent[0]
            let letterA = source[i - 1]
            let rowOffset = Int(letterA) * 26
            let previousA: UInt8 = i > 1 ? source[i - 2] : 255
            for j in 1...countB {
                let letterB = target[j - 1]
                let sub = rowOne[j - 1] + costs[rowOffset + Int(letterB)]
                let ins = rowCurrent[j - 1] + 0.90
                let del = rowOne[j] + 0.85
                var best = sub < ins ? sub : ins
                if del < best { best = del }
                if i > 1 && j > 1 && letterA == target[j - 2] && previousA == letterB {
                    let transpose = rowTwo[j - 2] + 0.45
                    if transpose < best { best = transpose }
                }
                rowCurrent[j] = best
                if best < rowMin { rowMin = best }
            }
            if rowMin > maxCost { return maxCost + 1.0 }
            swap(&rowTwo, &rowOne)
            swap(&rowOne, &rowCurrent)
        }
        return rowOne[countB]
    }

    func isCommonWord(_ lower: String) -> Bool {
        candidateWords.contains(lower)
    }

    func similarSoundingWords(_ word: String) -> [String] {
        let sound = Self.phoneticKey(word)
        guard sound.count >= 2 else { return [] }
        return byPhonetic[sound, default: []].prefix(24).filter {
            $0 != word && $0.first == word.first && abs($0.count - word.count) <= 1
                && (sound.count >= 3 || word.last == $0.last)
                && $0.last != "s" && zipfFrequency($0) >= 3.6 && Self.editDistanceWithin(word, $0, limit: 2)
        }
    }

    /// Returns true if the match sits inside a URL, dotted filename (`llama.cpp`),
    /// file path, identifier (`foo_bar`), handle (`@user`, `#tag`), or XML tag (`</text>`).
    static func isEmbeddedIdentifier(range: NSRange, in nsText: NSString, excludeApostrophes: Bool = false) -> Bool {
        if range.location > 0 {
            let prev = nsText.substring(with: NSRange(location: range.location - 1, length: 1))
            if [".", "/", "_", "<", "@", "#", "-", "`"].contains(prev) {
                return true
            }
            if excludeApostrophes && (prev == "'" || prev == "\u{2019}") {
                return true
            }
        }
        let afterLoc = range.location + range.length
        if afterLoc < nsText.length {
            let next = nsText.substring(with: NSRange(location: afterLoc, length: 1))
            if next == "." && afterLoc + 1 < nsText.length {
                let afterDot = nsText.substring(with: NSRange(location: afterLoc + 1, length: 1))
                if afterDot.first?.isLetter == true || afterDot.first?.isNumber == true {
                    return true
                }
            }
            if ["/", "_", ">", "-", "@", "`"].contains(next) {
                return true
            }
            if next == ":" && afterLoc + 2 < nsText.length
                && nsText.substring(with: NSRange(location: afterLoc, length: 3)) == "://"
            {
                return true
            }
            if excludeApostrophes && (next == "'" || next == "\u{2019}") {
                return true
            }
        }
        return false
    }

    /// Words in `text` that are two words typed without the space between
    /// them, each with the two words. `appleMap` holds Apple's guesses for
    /// the words it flags. No single model tag splits a word in two.
    func missingSpaces(in text: String, appleMap: [String: [String]]) -> [(word: String, split: String)] {
        let nsText = text as NSString
        var results: [(word: String, split: String)] = []
        var seen = Set<String>()
        for match in Self.spacedWord.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            if Self.isEmbeddedIdentifier(range: match.range, in: nsText, excludeApostrophes: true) { continue }
            let word = nsText.substring(with: match.range)
            let lower = word.lowercased()
            guard !seen.contains(lower), !Self.uppercasedTechAcronyms.contains(lower), Self.mixedCaseBrands[lower] == nil,
                  !word.dropFirst().contains(where: \.isUppercase) else { continue }
            let suggestions = appleMap[word]
            let startsSentence = word != lower && Self.isSentenceStart(nsText.substring(to: match.range.location))
            var split: String?
            if startsSentence, let parts = missingSpace(in: lower, suggestions: nil),
               parts.split(separator: " ").allSatisfy({ Self.boundaryWords.contains(String($0)) }) {
                split = parts.prefix(1).uppercased() + parts.dropFirst()
            } else if startsSentence, let first = suggestions?.first, first.contains(" "), first.filter({ $0 != " " }) == word {
                split = first
            } else if word == lower, !candidateWords.contains(lower) || (word.hasPrefix("out") && zipfFrequency(lower) < 3.5) {
                split = missingSpace(in: lower, suggestions: suggestions)
            }
            guard let split else { continue }
            seen.insert(lower)
            results.append((word, split))
        }
        return results
    }

    /// Words in `text` that Apple reads as a possessive typed without its
    /// apostrophe ("babys", "childrens"), each with Apple's spelling.
    func missingPossessives(in text: String, appleMap: [String: [String]]) -> [(word: String, possessive: String)] {
        appleMap.compactMap { word, guesses in
            guard word == word.lowercased(), word.hasSuffix("s"), let first = guesses.first, first == word.dropLast() + "'s",
                  isCommonWord(String(word.dropLast())), !isCommonWord(word) || Self.irregularPossessives.contains(word)
            else { return nil }
            return (word, first)
        }.sorted { $0.word < $1.word }
    }

    private static let irregularPossessives: Set<String> = ["childrens", "mens", "womens"]

    private static let spacedWord = try! NSRegularExpression(pattern: #"\b[A-Za-z]{3,}\b"#)

    private func hasStrongSpellingSuggestion(for word: String, suggestions: [String]?) -> Bool {
        guard let first = suggestions?.first, isCommonWord(first) else { return false }
        return Self.editDistanceWithin(word, first, limit: 1)
    }

    // Without an explicit suggestion, require a common boundary word.
    // Two dictionary entries alone would break compounds and names.
    private static let boundaryWords: Set<String> = [
        "the", "to", "on", "of", "at", "in", "for", "by", "it", "is", "as", "an", "or",
        "and", "with", "from", "my", "our", "your", "we", "they", "you", "me", "us",
        "he", "she", "them", "her", "his", "can", "will", "not", "this", "that", "be",
    ]

    private static let unsplitTitleAbbreviations: Set<String> = ["mr", "ms", "dr", "st"]

    private func missingSpace(in word: String, suggestions: [String]?) -> String? {
        guard (4...22).contains(word.count) else { return nil }
        let parts = suggestions?.compactMap { guess -> String? in
            let spaced = guess.replacingOccurrences(of: "-", with: " ")
            guard spaced.contains(" "), spaced.filter({ $0 != " " }) == word else { return nil }
            return spaced
        } ?? []
        for index in 2...(word.count - 2) {
            let first = String(word.prefix(index))
            let second = String(word.dropFirst(index))
            guard isCommonWord(first), isCommonWord(second) else { continue }
            let split = first + " " + second
            if parts.contains(split), suggestions?.first == split,
               min(zipfFrequency(first), zipfFrequency(second)) >= 3.5 { return split }
            if Self.unsplitTitleAbbreviations.contains(second) { continue }
            if hasStrongSpellingSuggestion(for: word, suggestions: suggestions),
               !(Self.boundaryWords.contains(first) && Self.boundaryWords.contains(second)) { continue }
            if first == "out", zipfFrequency(second) >= 5.0 { return split }
            guard Self.boundaryWords.contains(first) || Self.boundaryWords.contains(second) else { continue }
            if parts.contains(split) { return split }
            if suggestions != nil, min(zipfFrequency(first), zipfFrequency(second)) >= 4.7 { return split }
            if min(zipfFrequency(first), zipfFrequency(second)) >= 5.5 { return split }
        }
        return nil
    }

    static func isSentenceStart(_ prefix: String) -> Bool {
        guard let last = prefix.last(where: { !$0.isWhitespace || $0.isNewline }) else { return true }
        return last.isNewline || ".!?".contains(last)
    }

    /// Apple's other English dictionaries that this device has. A word any of
    /// them accepts is not a misspelling, whatever the American one says.
    @MainActor
    private static let regionalDictionaries: [String] = {
        #if os(macOS)
        let available = NSSpellChecker.shared.availableLanguages
        #elseif os(iOS)
        let available = UITextChecker.availableLanguages
        #else
        let available: [String] = []
        #endif
        // Not Singapore's: it accepts "teh" (tea), the commonest typing slip in English.
        return ["en_GB", "en_AU", "en_CA", "en_IN", "en_NZ", "en_ZA"].filter(available.contains)
    }()

    /// Set by tests and evaluation scripts to supply recorded guesses, so a
    /// result doesn't depend on the machine's spell checker.
    nonisolated(unsafe) static var appleSpellGuessesOverride: ((String) -> [String: [String]])?

    /// Queries Apple's on-device spell-checker (`UITextChecker` / `NSSpellChecker`).
    @MainActor
    static func appleSpellGuesses(for text: String) -> [String: [String]] {
        if let appleSpellGuessesOverride { return appleSpellGuessesOverride(text) }
        let nsText = text as NSString
        var output: [String: [String]] = [:]
        var offset = 0

        #if os(iOS)
        let checker = UITextChecker()
        let fullRange = NSRange(location: 0, length: nsText.length)
        #elseif os(macOS)
        let checker = NSSpellChecker.shared
        #endif

        while offset < nsText.length && output.count < 24 {
            #if os(macOS)
            let range = checker.checkSpelling(
                of: text, startingAt: offset, language: "en_US",
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            )
            #elseif os(iOS)
            let range = checker.rangeOfMisspelledWord(
                in: text, range: fullRange, startingAt: offset, wrap: false, language: "en_US"
            )
            #else
            let range = NSRange(location: NSNotFound, length: 0)
            #endif

            let endOffset = range.location + range.length
            guard range.location != NSNotFound,
                  range.length > 0,
                  endOffset > offset,
                  endOffset <= nsText.length
            else { break }
            offset = endOffset

            let word = nsText.substring(with: range)
            guard output[word] == nil else { continue }
            // "favourite", "braai" and "arvo" are spelled right somewhere English is written.
            let acceptedElsewhere = regionalDictionaries.contains { language in
                #if os(macOS)
                checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                      inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
                #elseif os(iOS)
                checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: range.length),
                                              startingAt: 0, wrap: false, language: language).location == NSNotFound
                #else
                false
                #endif
            }
            if acceptedElsewhere { continue }
            #if os(macOS)
            let rawGuesses = checker.guesses(forWordRange: range, in: text, language: "en_US", inSpellDocumentWithTag: 0) ?? []
            #elseif os(iOS)
            let rawGuesses = checker.guesses(forWordRange: range, in: text, language: "en_US") ?? []
            #else
            let rawGuesses: [String] = []
            #endif
            output[word] = Array(rawGuesses.prefix(8))
        }
        return output
    }

    // Preserve measurements and mid-sentence names such as Professor Um.
    // Replies like "uh uh" and quoted terms are already masked here.
    private static let hesitation = try! NSRegularExpression(
        pattern: #"(?<!\S)(?<!\d\h{1,8})(?:u|^U|(?<=[.!?]\h{1,8})U)(?:m+|h+)(?:,\h+(?=\p{L})|\h+(?=\p{Ll}|I\b))(?!(?i:oh|huh|uh)\b)"#
    )

    static func removingHesitations(in text: String) -> String {
        hesitation.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    // Dictation only. Require a date cue and two weekdays: "no wait" alone
    // can mean there was no delay, and arbitrary words can be names.
    private static let weekdayCorrection: NSRegularExpression = {
        let weekday = "(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)"
        return try! NSRegularExpression(
            pattern: #"\b(on|for|until|by|this|next|last|from|every)\h+\#(weekday),?\h+no,?\h+wait,?\h+(\#(weekday))(?=$|[\s.,!?;:])"#,
            options: .caseInsensitive
        )
    }()

    static func resolvingSpokenWeekdayCorrections(in text: String) -> String {
        weekdayCorrection.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1 $2")
    }

    /// Restore unambiguous missing word boundaries before asking the model
    /// to choose between similarly spelled words.
    static func restoreMissingApostrophes(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\b[A-Za-z]{2,9}\\b") else { return text }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            if isEmbeddedIdentifier(range: match.range, in: nsText, excludeApostrophes: true) { continue }
            let word = nsText.substring(with: match.range)
            if word.dropFirst().contains(where: \.isUppercase) { continue }
            let lower = word.lowercased()
            if ["shes", "hes"].contains(lower), word != lower {
                let prefix = nsText.substring(to: match.range.location)
                guard isSentenceStart(prefix),
                      prefix.range(of: #"\b[A-Z][a-z]+ \#(word)\b"#, options: .regularExpression) == nil else { continue }
                let following = nsText.substring(from: NSMaxRange(match.range))
                if following.range(of: #"^ (?:and|or|is|was|has)\b"#, options: .regularExpression) != nil { continue }
            }
            if ["hows", "whens"].contains(lower) {
                let prefix = nsText.substring(to: match.range.location)
                let suffix = nsText.substring(from: NSMaxRange(match.range))
                if prefix.range(of: #"(?i)\b(?:the|these|those|some|many|all|my|your|our|their) $"#, options: .regularExpression) != nil
                    || suffix.range(of: #"^ (?:and|or)\b"#, options: .regularExpression) != nil { continue }
            }
            let opening: String?
            if lower == "lets", isSentenceStart(nsText.substring(to: match.range.location)) {
                opening = "let's"
            } else if lower == "its",
                      nsText.substring(from: NSMaxRange(match.range)).range(of: #"^ been\b"#, options: .regularExpression) != nil {
                opening = "it's"
            } else {
                opening = nil
            }
            guard let fixed = opening ?? missingApostropheContractions[lower] ?? joinedWords[lower] else { continue }
            if fixed.contains(" "), word.first?.isUppercase == true,
               !isSentenceStart(nsText.substring(to: match.range.location)) { continue }
            if fixed.hasPrefix("I'"), word.first?.isUppercase == true {
                let prefix = nsText.substring(to: match.range.location)
                if let previous = prefix.split(whereSeparator: \.isWhitespace).last,
                   previous.count > 1, previous.first?.isUppercase == true, previous.last?.isLetter == true,
                   !contractionOpeners.contains(previous.lowercased()) { continue }
            }
            let replacement: String
            if fixed.hasPrefix("I'") {
                replacement = fixed
            } else if word.first?.isUppercase == true {
                replacement = fixed.prefix(1).uppercased() + fixed.dropFirst()
            } else {
                replacement = fixed
            }
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static let contractionOpeners: Set<String> = [
        "if", "when", "while", "unless", "since", "because", "although", "though", "whether",
        "and", "but", "or", "so", "now", "then", "that", "what", "where", "why", "how",
        "maybe", "sometimes", "usually", "yes", "no", "well", "sorry", "think", "guess",
    ]

    private static let joinedWords = [
        "everytime": "every time", "alot": "a lot", "atleast": "at least",
        "aswell": "as well", "infront": "in front", "ofcourse": "of course",
        "alittle": "a little", "eachother": "each other",
    ]

    static let missingApostropheContractions: [String: String] = [
        "dont": "don't",
        "doesnt": "doesn't",
        "dosent": "doesn't",
        "didnt": "didn't",
        "cant": "can't",
        "wont": "won't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "havent": "haven't",
        "hasnt": "hasn't",
        "hadnt": "hadn't",
        "wouldnt": "wouldn't",
        "couldnt": "couldn't",
        "shouldnt": "shouldn't",
        "mustnt": "mustn't",
        "im": "I'm",
        "ive": "I've",
        "shes": "she's",
        "hes": "he's",
        "thatll": "that'll",
        "itll": "it'll",
        "wedve": "we'd have",
        "couldve": "could've",
        "shouldve": "should've",
        "wouldve": "would've",
        "mightve": "might've",
        "youre": "you're",
        "youve": "you've",
        "youll": "you'll",
        "youd": "you'd",
        "theyre": "they're",
        "theyve": "they've",
        "theyll": "they'll",
        "weve": "we've",
        "thats": "that's",
        "theres": "there's",
        "whats": "what's",
        "hows": "how's",
        "whens": "when's",
        "whos": "who's",
        "heres": "here's",
        "wheres": "where's",
        "aint": "ain't",
    ]

    /// Replaces unambiguous lowercase tech brand names (`ios` -> `iOS`, `github` -> `GitHub`),
    /// standard technical acronyms (`svg` -> `SVG`, `sql` -> `SQL`, `ui` -> `UI`), capitalizes
    /// sentence starts (preserving lowercase-leading brands like `iOS`/`iPhone`), and adds
    /// the missing comma after leading `No`/`Yes` interjections.
    static func postPolish(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: "\\b[A-Za-z][a-z0-9]{1,15}\\b") {
            let nsText = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: nsText.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: result)
                for match in matches.reversed() {
                    if isEmbeddedIdentifier(range: match.range, in: nsText) { continue }
                    let word = nsText.substring(with: match.range)
                    // Short title-case names can also be acronyms (e.g. Ios).
                    if word.count > 3 || word.first?.isLowercase == true,
                       let brand = mixedCaseBrands[word.lowercased()] {
                        mutable.replaceCharacters(in: match.range, with: brand)
                        continue
                    }
                    if uppercasedTechAcronyms.contains(word) {
                        if word == "ml" || word == "ram" {
                            let before = nsText.substring(to: match.range.location)
                            if word == "ml", before.last(where: { !$0.isWhitespace })?.isNumber == true { continue }
                            if word == "ram" && !hasMemoryContext(result) { continue }
                        }
                        if word == "rest" {
                            let tailStart = match.range.location + match.range.length
                            let tailLen = min(10, nsText.length - tailStart)
                            let tail = nsText.substring(with: NSRange(location: tailStart, length: tailLen)).lowercased()
                            if tail.range(of: "^\\s+api\\b", options: .regularExpression) != nil {
                                mutable.replaceCharacters(in: match.range, with: "REST")
                            }
                            continue
                        }
                        mutable.replaceCharacters(in: match.range, with: word.uppercased())
                    }
                }
                result = mutable as String
            }
        }

        let interjectionRegex = try? NSRegularExpression(
            pattern: "^(No|Yes)\\s+(really|nothing|definitely|absolutely|seriously|totally|actually|honestly|wait)\\b"
        )
        let lines = result.split(separator: "\n", omittingEmptySubsequences: false).map { rawLine -> String in
            var line = String(rawLine)
            let firstToken = String(line.prefix(while: { $0.isLetter || $0.isNumber }))
            if let first = line.first, first.isLowercase, !firstToken.contains(where: \.isUppercase) {
                line = first.uppercased() + line.dropFirst()
            }
            if let interjectionRegex {
                let range = NSRange(location: 0, length: (line as NSString).length)
                line = interjectionRegex.stringByReplacingMatches(in: line, range: range, withTemplate: "$1, $2")
            }
            return line
        }
        return lines.joined(separator: "\n")
    }

    private static func hasMemoryContext(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:memory|computer|laptop|desktop|processor|upgrade|cpu|gpu|\d*\s*[gmt]b)\b"#,
                   options: .regularExpression) != nil
    }

    // MARK: - QWERTY-Weighted Damerau-Levenshtein

    private static let qwertyPositions: [Character: (Double, Double)] = {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let offsets = [0.0, 0.3, 0.8]
        var map: [Character: (Double, Double)] = [:]
        for (rowIndex, row) in rows.enumerated() {
            for (colIndex, ch) in row.enumerated() {
                map[ch] = (Double(colIndex) + offsets[rowIndex], Double(rowIndex))
            }
        }
        return map
    }()

    static func qwertySubstitutionCost(_ first: Character, _ second: Character) -> Double {
        if first == second { return 0.0 }
        guard let posA = qwertyPositions[first], let posB = qwertyPositions[second] else { return 1.0 }
        let distance = hypot(posA.0 - posB.0, posA.1 - posB.1)
        if distance <= 1.25 { return 0.35 }
        if distance <= 2.15 { return 0.70 }
        return 1.0
    }

    static func qwertyDamerauDistance(
        _ source: String, _ target: String, maxCost: Double = 5.0, substitutionPenalty: Double = 0
    ) -> Double {
        if substitutionPenalty == 0,
           let (lettersA, _) = asciiLettersAndMask(source),
           let (lettersB, _) = asciiLettersAndMask(target)
        {
            if lettersA.isEmpty { return Double(lettersB.count) * 0.90 }
            if lettersB.isEmpty { return Double(lettersA.count) * 0.85 }
            if Double(abs(lettersA.count - lettersB.count)) > maxCost + 1.0 { return maxCost + 1.0 }
            var rowTwo = [Double](repeating: 0, count: lettersB.count + 1)
            var rowOne = [Double](repeating: 0, count: lettersB.count + 1)
            var rowCurrent = [Double](repeating: 0, count: lettersB.count + 1)
            return fastAsciiQwertyDistance(
                lettersA, lettersB, maxCost: maxCost,
                rowTwo: &rowTwo, rowOne: &rowOne, rowCurrent: &rowCurrent
            )
        }
        let a = Array(source)
        let b = Array(target)
        let countA = a.count
        let countB = b.count
        if countA == 0 { return Double(countB) * 0.90 }
        if countB == 0 { return Double(countA) * 0.85 }
        if Double(abs(countA - countB)) > maxCost + 1.0 { return maxCost + 1.0 }

        var dp = Array(repeating: Array(repeating: 0.0, count: countB + 1), count: countA + 1)
        for i in 1...countA { dp[i][0] = Double(i) * 0.85 }
        for j in 1...countB { dp[0][j] = Double(j) * 0.90 }

        for i in 1...countA {
            var rowMin = 999.0
            let charA = a[i - 1]
            for j in 1...countB {
                let charB = b[j - 1]
                let sub = dp[i - 1][j - 1] + qwertySubstitutionCost(charA, charB) + (charA == charB ? 0 : substitutionPenalty)
                let ins = dp[i][j - 1] + 0.90
                let del = dp[i - 1][j] + 0.85
                var best = min(sub, min(ins, del))
                if i > 1 && j > 1 && charA == b[j - 2] && a[i - 2] == charB {
                    best = min(best, dp[i - 2][j - 2] + 0.45)
                }
                dp[i][j] = best
                if best < rowMin { rowMin = best }
            }
            if rowMin > maxCost { return maxCost + 1.0 }
        }
        return dp[countA][countB]
    }

    // MARK: - Phonetic Encoding (English Consonant-Skeleton Metaphone)

    static func phoneticKey(_ word: String) -> String {
        let chars = Array(word.lowercased())
        guard !chars.isEmpty else { return "" }
        var output = ""
        var index = 0
        let count = chars.count

        func at(_ offset: Int) -> Character? {
            let pos = index + offset
            return (pos >= 0 && pos < count) ? chars[pos] : nil
        }

        // Silent leading consonant pairs
        if count >= 2 {
            let pair = String(chars[0...1])
            if pair == "kn" || pair == "gn" || pair == "pn" || pair == "wr" || pair == "ps" {
                index = 1
            } else if pair == "wh" {
                output.append("W")
                index = 2
            }
        }

        while index < count {
            let ch = chars[index]
            let next = at(1)
            if index > 0 && ch == chars[index - 1] && ch != "c" {
                index += 1
                continue
            }
            switch ch {
            case "a", "e", "i", "o", "u":
                if index == 0 { output.append("A") }
            case "b":
                if !(index == count - 1 && at(-1) == "m") { output.append("P") }
            case "c":
                if next == "h" {
                    output.append("X")
                    index += 1
                } else if next == "i" || next == "e" || next == "y" {
                    output.append("S")
                } else {
                    output.append("K")
                }
            case "d":
                if next == "g" && (at(2) == "e" || at(2) == "i" || at(2) == "y") {
                    output.append("J")
                    index += 1
                } else {
                    output.append("T")
                }
            case "f": output.append("F")
            case "g":
                if next == "h" {
                    if index == 0 { output.append("K") }
                    index += 1
                } else if next == "n" && index == count - 2 {
                    index += 1
                } else if next == "e" || next == "i" || next == "y" {
                    output.append("J")
                } else {
                    output.append("K")
                }
            case "h":
                if let n = next, "aeiou".contains(n), (index == 0 || !("aeiou".contains(at(-1) ?? " "))) {
                    output.append("H")
                }
            case "j": output.append("J")
            case "k": output.append("K")
            case "l": output.append("L")
            case "m": output.append("M")
            case "n": output.append("N")
            case "p":
                if next == "h" {
                    output.append("F")
                    index += 1
                } else {
                    output.append("P")
                }
            case "q": output.append("K")
            case "r": output.append("R")
            case "s":
                if next == "h" {
                    output.append("X")
                    index += 1
                } else if next == "i" && (at(2) == "o" || at(2) == "a") {
                    output.append("X")
                } else {
                    output.append("S")
                }
            case "t":
                if next == "h" {
                    output.append("0")
                    index += 1
                } else if next == "i" && (at(2) == "o" || at(2) == "a") {
                    output.append("X")
                } else {
                    output.append("T")
                }
            case "v": output.append("F")
            case "w":
                if let n = next, "aeiou".contains(n) { output.append("W") }
            case "x": output.append("KS")
            case "y":
                if let n = next, "aeiou".contains(n) { output.append("Y") }
            case "z": output.append("S")
            default: break
            }
            index += 1
        }
        return output
    }

    static func editDistanceWithin(_ first: String, _ second: String, limit: Int) -> Bool {
        let a = Array(first)
        let b = Array(second)
        if a.isEmpty { return b.count <= limit }
        if b.isEmpty { return a.count <= limit }
        if abs(a.count - b.count) > limit { return false }
        if a == b { return true }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var curr = Array(repeating: 0, count: b.count + 1)
            curr[0] = i
            var rowMin = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let val = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
                curr[j] = val
                if val < rowMin { rowMin = val }
            }
            if rowMin > limit { return false }
            prev = curr
        }
        return prev[b.count] <= limit
    }

    // MARK: - General Confusables & Mixed-Case Brands

    static let confusableMap: [String: [String]] = {
        let groups: [[String]] = [
            ["their", "there", "they're"],
            ["your", "you're", "tour", "four"],
            ["its", "it's"],
            ["then", "than"],
            ["to", "too", "two"],
            ["affect", "effect"],
            ["accept", "except"],
            ["principal", "principle"],
            ["lose", "loose"],
            ["complement", "compliment"],
            ["stationary", "stationery"],
            ["discrete", "discreet"],
            ["weather", "whether"],
            ["passed", "past"],
            ["peace", "piece"],
            ["brake", "break"],
            ["hear", "here"],
            ["know", "no"],
            ["knew", "new"],
            ["right", "write", "rite"],
            ["sight", "site", "cite"],
            ["desert", "dessert"],
            ["advice", "advise"],
            ["device", "devise"],
            ["breath", "breathe"],
            ["council", "counsel"],
            ["ensure", "insure", "assure"],
            ["farther", "further"],
            ["fewer", "less"],
            ["lead", "led"],
            ["miner", "minor"],
            ["miners", "minors"],
            ["form", "from"],
            ["of", "or", "off", "for"],
            ["ads", "adds"],
            ["an", "and", "in", "on"],
            ["it", "is", "if", "in"],
            ["the", "they", "them", "then"],
            ["that", "than", "what"],
            ["thing", "think"],
            ["toy", "you"],
            ["yes", "yet"],
            ["were", "where", "we're"],
            ["whose", "who's"],
            ["quiet", "quite"],
            ["role", "roll"],
            ["peak", "peek", "pique"],
            ["plain", "plane"],
            ["capital", "capitol"],
            ["allowed", "aloud"],
            ["savor", "savior"],
            ["lesser", "lessor"],
            ["imaging", "imagine"],
            ["opinion", "option"],
            ["opinions", "options"],
            ["wandering", "wondering"],
            ["definite", "defiant"],
            ["definitely", "defiantly"],
            ["personal", "personnel"],
            ["moral", "morale"],
            ["coarse", "course"],
            ["waive", "wave"],
            ["waist", "waste"],
            ["seam", "seem"],
            ["sole", "soul"],
            ["tail", "tale"],
            ["calender", "calendar"],
        ]
        var map: [String: Set<String>] = [:]
        for group in groups {
            for word in group {
                map[word, default: []].formUnion(group.filter { $0 != word })
            }
        }
        return map.mapValues { Array($0).sorted() }
    }()

    static let uppercasedTechAcronyms: Set<String> = [
        "svg", "api", "cli", "sql", "llm", "gpu", "cpu", "ram", "ssh", "dns",
        "tls", "ssl", "url", "uri", "xml", "yml", "yaml", "json", "html", "css",
        "sdk", "ide", "ota", "btc", "eth", "agi", "fsd", "iam", "aws", "gcp",
        "ec2", "s3", "cdn", "vpc", "oom", "jwt", "rpc", "grpc", "http", "https",
        "tcp", "udp", "ui", "ux", "qa", "qc", "ci", "cd", "pr", "kv", "os", "db", "ip",
        "adas", "rest", "ai", "ml", "vr", "ar", "xr",
    ]

    static let mixedCaseBrands: [String: String] = [
        "ios": "iOS",
        "macos": "macOS",
        "ipados": "iPadOS",
        "watchos": "watchOS",
        "github": "GitHub",
        "gitlab": "GitLab",
        "openai": "OpenAI",
        "mysql": "MySQL",
        "postgresql": "PostgreSQL",
        "javascript": "JavaScript",
        "typescript": "TypeScript",
        "iphone": "iPhone",
        "ipad": "iPad",
        "macbook": "MacBook",
        "airpods": "AirPods",
        "youtube": "YouTube",
        "linkedin": "LinkedIn",
        "saas": "SaaS",
        "graphql": "GraphQL",
        "pytorch": "PyTorch",
        "tensorflow": "TensorFlow",
        "coreml": "CoreML",
        "xcode": "Xcode",
        "android": "Android",
        "tesla": "Tesla",
        "teslas": "Teslas",
        "waymo": "Waymo",
    ]

}
