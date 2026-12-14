import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Layer 1 of SimplePolish's blended cleanup pipeline: combines Apple's on-device
/// spell-checker with keyboard-layout-weighted edit distance (QWERTY), phonetic
/// matching (simplified Double Metaphone), a compact modern English lexicon, and
/// general English confusable/homophone groups.
///
/// Pure Swift, ~4 MB RAM when indexed, <2 ms per paragraph, shared by iPhone and Mac.
final class SpellingEngine: @unchecked Sendable {
    private let frequencies: [String: Float]
    private let candidateWords: Set<String>
    private let byPhonetic: [String: [String]]
    private let byLength: [Int: [String]]

    /// Loads a tab-separated `word\tzipf[\tis_candidate]` lexicon file.
    /// Every word's `zipf` protects modern English vocabulary (`normies`, `backend`, `debugging`,
    /// `codebase`, `lidar`) from false spelling flags, while `is_candidate=1` excludes proper-noun-only
    /// names (`markle`, `winslow`) from being suggested as typo replacements.
    init(lexiconURL: URL) throws {
        let content = try String(contentsOf: lexiconURL, encoding: .utf8)
        var freqs: [String: Float] = [:]
        var candidates = Set<String>()
        var phonetic: [String: [String]] = [:]
        var lengthBuckets: [Int: [String]] = [:]
        freqs.reserveCapacity(65_000)
        candidates.reserveCapacity(45_000)

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = rawLine.split(separator: "\t")
            guard parts.count >= 2, let zipf = Float(parts[1]) else { continue }
            let word = String(parts[0])
            let isCandidate = parts.count < 3 || parts[2] == "1"
            freqs[word] = zipf
            if isCandidate {
                candidates.insert(word)
                lengthBuckets[word.count, default: []].append(word)
                let code = Self.phoneticKey(word)
                if !code.isEmpty {
                    phonetic[code, default: []].append(word)
                }
            }
        }
        self.frequencies = freqs
        self.candidateWords = candidates
        self.byPhonetic = phonetic
        self.byLength = lengthBuckets
    }

    func zipfFrequency(_ word: String) -> Float {
        frequencies[word.lowercased()] ?? 0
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

    /// Suggests ranked replacement candidates for a misspelled word by blending
    /// Apple spell-checker guesses, phonetic matches, and QWERTY edit distance.
    func suggest(for word: String, appleGuesses: [String] = [], limit: Int = 5) -> [String] {
        let lower = word.lowercased()
        let length = lower.count
        guard length >= 2 else { return [] }

        var pool = Set<String>()
        var appleCasing: [String: String] = [:]
        var appleRank: [String: Int] = [:]
        for (index, guess) in appleGuesses.enumerated() {
            let trimmedGuess = guess.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedGuess.isEmpty else { continue }
            if trimmedGuess.contains(" ") && trimmedGuess.replacingOccurrences(of: " ", with: "").lowercased() != lower {
                continue
            }
            let guessLower = trimmedGuess.lowercased()
            pool.insert(guessLower)
            if appleCasing[guessLower] == nil { appleCasing[guessLower] = trimmedGuess }
            if appleRank[guessLower] == nil { appleRank[guessLower] = index }
        }

        let targetCode = Self.phoneticKey(lower)
        if !targetCode.isEmpty {
            for candidate in byPhonetic[targetCode] ?? [] {
                pool.insert(candidate)
            }
            if targetCode.count >= 3, let targetFirst = targetCode.first {
                for (code, words) in byPhonetic where code.first == targetFirst && abs(code.count - targetCode.count) <= 2 {
                    if Self.editDistanceWithin(targetCode, code, limit: 2) {
                        for candidate in words.prefix(25) { pool.insert(candidate) }
                    }
                }
            }
        }

        let maxLengthDiff = length >= 6 ? 2 : 1
        let lowerChars = Set(lower)
        let firstChar = lower.first
        let secondChar = lower.dropFirst().first
        for candidateLength in max(2, length - maxLengthDiff)...(length + maxLengthDiff) {
            for candidate in byLength[candidateLength] ?? [] {
                guard (frequencies[candidate] ?? 0) >= 2.6 else { continue }
                let candFirst = candidate.first
                let startsNearby = candFirst == firstChar || candFirst == secondChar
                if !startsNearby {
                    let overlap = candidate.reduce(0) { $0 + (lowerChars.contains($1) ? 1 : 0) }
                    guard Double(overlap) >= Double(min(length, candidateLength)) * 0.5 else { continue }
                }
                pool.insert(candidate)
            }
        }

        let maxDistance: Double = length >= 7 ? 3.6 : (length >= 5 ? 2.6 : 1.8)
        var scored: [(word: String, score: Double)] = []
        scored.reserveCapacity(pool.count)

        for candidate in pool where candidate != lower {
            let zipf = frequencies[candidate] ?? 0
            let rank = appleRank[candidate]
            if zipf < 1.8 && rank == nil { continue }
            let distance = Self.qwertyDamerauDistance(lower, candidate, maxCost: maxDistance + 1.2)
            let candCode = Self.phoneticKey(candidate)
            var phoneticBonus = 0.0
            if !targetCode.isEmpty && targetCode == candCode {
                phoneticBonus = -0.95
            } else if !targetCode.isEmpty && targetCode.first == candCode.first && Self.editDistanceWithin(targetCode, candCode, limit: 1) {
                phoneticBonus = -0.45
            }
            if distance > maxDistance && phoneticBonus == 0.0 && rank == nil { continue }

            let firstBonus = candidate.first == firstChar ? -0.25 : 0.0
            let freqBonus = -0.22 * Double(max(0, zipf - 2.0))
            let appleBonus = rank.map { -0.35 + 0.06 * Double($0) } ?? 0.0
            scored.append((candidate, distance + phoneticBonus + firstBonus + freqBonus + appleBonus))
        }

        scored.sort { $0.score == $1.score ? $0.word < $1.word : $0.score < $1.score }
        var results: [String] = []
        var seen = Set<String>()
        for entry in scored.prefix(limit) {
            var display = appleCasing[entry.word] ?? entry.word
            if word.first?.isUppercase == true && display.first?.isLowercase == true {
                display = display.prefix(1).uppercased() + display.dropFirst()
            }
            let key = display.lowercased()
            if seen.insert(key).inserted {
                results.append(display)
            }
        }
        return results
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

    /// An absent key means Apple didn't flag the word. An empty list means it
    /// did, but had no guesses. Gaps in our small lexicon aren't typos: an
    /// unflagged word is only offered what the sentence itself predicts.
    /// Runs off the main actor so phonetic/QWERTY scoring never blocks the keyboard UI thread.
    func spellingCandidates(
        for text: String,
        appleMap: [String: [String]],
        maxWords: Int = 12
    ) -> [(word: String, candidates: [String], appleCandidates: Set<String>)] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        var results: [(word: String, candidates: [String], appleCandidates: Set<String>)] = []
        var unflagged: [(word: String, candidates: [String], appleCandidates: Set<String>)] = []
        var seen = Set<String>()

        guard let regex = try? NSRegularExpression(pattern: "\\b[A-Za-z]{3,}\\b") else { return [] }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            if results.count >= maxWords { break }
            if Self.isEmbeddedIdentifier(range: match.range, in: nsText, excludeApostrophes: true) {
                continue
            }

            let word = nsText.substring(with: match.range)
            let lower = word.lowercased()
            guard !seen.contains(lower),
                  !Self.skippedLowercaseAcronyms.contains(lower),
                  !Self.uppercasedTechAcronyms.contains(lower),
                  Self.mixedCaseBrands[lower] == nil
            else { continue }
            guard !word.dropFirst().contains(where: \.isUppercase) else { continue }
            let suggestions = appleMap[word]
            if word != lower, Self.isSentenceStart(nsText.substring(to: match.range.location)),
               let split = missingSpace(in: lower, suggestions: nil),
               split.split(separator: " ").allSatisfy({ Self.boundaryWords.contains(String($0)) }) {
                let title = split.prefix(1).uppercased() + split.dropFirst()
                seen.insert(lower)
                results.append((word, [title], [title]))
                continue
            }
            if let first = suggestions?.first, first.contains(" "), first.filter({ $0 != " " }) == word,
               word != lower, Self.isSentenceStart(nsText.substring(to: match.range.location)) {
                seen.insert(lower)
                results.append((word, [first], [first]))
                continue
            }
            if word == lower, (!candidateWords.contains(lower) || (word.hasPrefix("out") && zipfFrequency(lower) < 3.5)),
               let split = missingSpace(in: lower, suggestions: suggestions) {
                seen.insert(lower)
                results.append((word, [split], [split]))
                continue
            }
            let wordZipf = frequencies[lower] ?? 0
            guard let appleGuesses = suggestions else {
                // Apple accepts fragments of foreign phrases and names, such
                // as "bak" and "pas". With no suggestions, only a word the
                // sentence strongly expects can replace one of these.
                // Each costs a model pass, and must not crowd out flagged words.
                if word == lower, wordZipf > 0, wordZipf < 3.9, !candidateWords.contains(lower), unflagged.count < 4 {
                    seen.insert(lower)
                    unflagged.append((word, [], []))
                }
                continue
            }
            if word == lower, word.hasSuffix("s"), let first = appleGuesses.first,
               first == word.dropLast() + "'s", isCommonWord(String(word.dropLast())),
               !isCommonWord(word) || Self.irregularPossessives.contains(word) {
                seen.insert(lower)
                results.append((word, [first], [first]))
                continue
            }
            // A last name often appears near the end of a suggestion list
            // for an ordinary word. Don't promote it above the common spelling.
            if word == lower, !hasStrongSpellingSuggestion(for: word, suggestions: suggestions),
               !candidateWords.contains(lower) || appleGuesses.first?.lowercased() == lower,
               let name = appleGuesses.first(where: { $0.lowercased() == lower && $0 != word }) {
                seen.insert(lower)
                results.append((word, [name], [lower]))
                continue
            }
            // Protect known modern English words (`normies`, `backend`, `debugging`, `codebase`, `lidar`, `handover`),
            // while still catching frequent internet misspellings flagged by Apple (`independant`, `calender`)
            // that are NOT in our clean candidate dictionary and have a very close Apple correction.
            if candidateWords.contains(lower) && wordZipf >= 2.2 {
                // The lexicon also holds rare entries Apple rejects, such as "lak".
                // Offer only far more common suggestions one letter away.
                let fixes = word == lower && wordZipf < 3 ? appleGuesses.filter {
                    isCommonWord($0) && zipfFrequency($0) >= wordZipf + 1.5 && Self.editDistanceWithin(lower, $0, limit: 1)
                } : []
                guard !fixes.isEmpty else { continue }
                seen.insert(lower)
                results.append((word, fixes, Set(fixes)))
                continue
            }
            if wordZipf >= 2.2 {
                let hasCloseAppleFix = appleGuesses.contains {
                    let g = $0.lowercased()
                    return g != lower && Self.qwertyDamerauDistance(lower, g, maxCost: 1.5) <= 0.90 && (frequencies[g] ?? 0) > wordZipf + 0.8
                }
                if !hasCloseAppleFix { continue }
            }

            if word.first?.isUppercase == true {
                if let first = appleGuesses.first, first.count >= 5, Self.calendarWords.contains(first),
                   nsText.substring(to: match.range.location).range(of: #"(?i)\b(?:on|in|by|until|from|next|last|this|for) $"#,
                                                                     options: .regularExpression) != nil,
                   Self.editDistanceWithin(lower, first.lowercased(), limit: 2) {
                    results.append((word, [first], [first.lowercased()]))
                    seen.insert(lower)
                    continue
                }
                // A sentence can start with an unfamiliar name. Require a close
                // first suggestion that's a common word, not a different name.
                guard Self.isSentenceStart(nsText.substring(to: match.range.location)) else { continue }
                if let first = appleGuesses.first?.lowercased(), candidateWords.contains(first),
                   zipfFrequency(first) >= 4,
                   isLikelyTypingSlip(lower, correction: first) ||
                     (appleGuesses.count == 1 && Self.isSingleKeySlip(lower, correction: first)) {
                    results.append((word, [first], [first]))
                    seen.insert(lower)
                    continue
                }
                // Otherwise let the sentence choose among the commonest words
                // a dropped, swapped or neighbouring key away ("Wich", "Which").
                // A different letter on a distant key is more often a name ("Dav").
                let nearby = appleGuesses.map { $0.lowercased() }.filter {
                    candidateWords.contains($0) && zipfFrequency($0) >= 5.5 && Self.editDistanceWithin(lower, $0, limit: 1)
                        && Self.qwertyDamerauDistance(lower, $0) <= ($0.count == lower.count ? 0.5 : 1)
                }
                guard !nearby.isEmpty else { continue }
                results.append((word, nearby, Set(nearby)))
                seen.insert(lower)
                continue
            }

            let unknown = wordZipf == 0 && word.count >= 5
            let ranked = plausibleSpellings(for: word, appleGuesses: appleGuesses, includeSounds: unknown)
            guard !ranked.isEmpty || unknown else { continue }
            seen.insert(lower)
            results.append((word, ranked, Set(appleGuesses.map { $0.lowercased() })))
        }
        return results + unflagged
    }

    private func plausibleSpellings(for word: String, appleGuesses: [String], includeSounds: Bool) -> [String] {
        let proposed = suggest(for: word, appleGuesses: appleGuesses, limit: 12)
        let ranked = proposed.prefix(6).filter {
            Self.plausibleCorrection(of: word, to: $0.lowercased(), suggested: appleGuesses.contains($0))
        }
        if word.count == 4, let first = appleGuesses.first, !ranked.contains(first), isCommonWord(first),
           Self.phoneticKey(word) == Self.phoneticKey(first), word.suffix(3) == first.suffix(3) {
            return ranked + [first]
        }
        guard includeSounds else { return ranked }
        let sound = Self.phoneticKey(word)
        let matches = byPhonetic[sound, default: []].prefix(24)
        var considered = Set(ranked)
        var alternatives: [String] = []
        for candidate in appleGuesses + proposed + Array(matches) {
            guard considered.insert(candidate).inserted, isCommonWord(candidate) else { continue }
            let sharedEnding = candidate == appleGuesses.first && word.count >= 8
                && candidate.suffix(5) == word.suffix(5) && Self.phoneticKey(candidate).first == sound.first
            if !sharedEnding && !Self.soundsSimilar(word, candidate) { continue }
            alternatives.append(candidate)
            if alternatives.count == 3 { break }
        }
        return ranked + alternatives
    }

    private func hasStrongSpellingSuggestion(for word: String, suggestions: [String]?) -> Bool {
        guard let first = suggestions?.first, isCommonWord(first) else { return false }
        return Self.editDistanceWithin(word, first, limit: 1)
    }

    static let calendarWords: Set<String> = [
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "March", "April", "May", "June", "July", "August",
        "September", "October", "November", "December",
    ]

    // Without an explicit suggestion, require a common boundary word.
    // Two dictionary entries alone would break compounds and names.
    private static let boundaryWords: Set<String> = [
        "the", "to", "on", "of", "at", "in", "for", "by", "it", "is", "as", "an", "or",
        "and", "with", "from", "my", "our", "your", "we", "they", "you", "me", "us",
        "he", "she", "them", "her", "his", "can", "will", "not", "this", "that", "be",
    ]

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

    /// Whether a word Apple accepted, but no dictionary of ours lists, may
    /// become a common word the sentence strongly expects. Only a dropped
    /// key or two swapped keys count; slang and names differ by more.
    func supportsUnflaggedCorrection(of original: String, to correction: String, score: Double) -> Bool {
        guard score >= -3, zipfFrequency(correction) >= 4,
              zipfFrequency(correction) >= zipfFrequency(original) + 1 else { return false }
        if original.count == correction.count { return original.sorted() == correction.sorted()
            && Self.qwertyDamerauDistance(original, correction) < 0.5 }
        guard correction.count == original.count + 1 else { return false }
        return correction.indices.contains { index in
            var shorter = correction
            shorter.remove(at: index)
            return shorter == original
        }
    }

    func supportsCorrection(of original: String, to correction: String, suggested: Bool, score: Double,
                            capitalized: Bool = false) -> Bool {
        // A suggestion outside the dictionary is as likely a name or a rare
        // word as the original ("leamington" for "lamington"). Keep the
        // writer's word unless the sentence expects the other one.
        if !isCommonWord(correction), score < -8 { return false }
        // A short capitalized word may be a name such as "Mor". Unless two of
        // its letters are swapped, the sentence must clearly expect the other word.
        if capitalized, original.count <= 4, score < -2, original.sorted() != correction.sorted() { return false }
        if original.count <= 4, original.first != correction.first, score < -6 { return false }
        if suggested, zipfFrequency(original) == 0, Self.isSingleKeySlip(original, correction: correction) { return true }
        if zipfFrequency(original) >= 1.85, score < -7.5 {
            return suggested && original.count >= 6 && score >= -12 &&
                Self.channelEvidence(from: original, to: correction) >= 2
        }
        // Several independent neighbouring-key slips in a long word can
        // leave Apple without a suggestion and the word split into pieces.
        if original.count >= 8, original.count == correction.count, original.prefix(2) == correction.prefix(2),
           original.last == correction.last, zipfFrequency(correction) >= 4,
           Self.qwertyDamerauDistance(original, correction) <= 0.22 * Double(original.count) { return true }
        if original.count >= 5, !suggested, score < -10,
           Self.speechKey(original) != Self.speechKey(correction),
           !isLikelyTypingSlip(original, correction: correction) { return false }
        if suggested, original.count >= 5, original.first == correction.first,
           Self.phoneticKey(original) == Self.phoneticKey(correction),
           Self.editDistanceWithin(original, correction, limit: 1) { return true }
        // Long words may be scored as several pieces. For a short unknown
        // word, a weak prediction needs a transposition or a repeated letter.
        if original.count >= 8 || score >= -12 { return true }
        return isLikelyTypingSlip(original, correction: correction)
    }

    private static func isSingleKeySlip(_ word: String, correction: String) -> Bool {
        word.count >= 5 && word.count == correction.count && word.first == correction.first
            && qwertyDamerauDistance(word, correction) < 0.5
    }

    private func isLikelyTypingSlip(_ original: String, correction: String) -> Bool {
        let distance = Self.qwertyDamerauDistance(original, correction)
        if distance <= 0.9 && (frequencies[original] != nil || original.sorted() == correction.sorted()) { return true }
        // Doubled or missing consonants preserve the rest of the spelling.
        guard original.count >= 6, distance <= 1.8 else { return false }
        return Self.collapsingRepeats(original) == Self.collapsingRepeats(correction)
    }

    static func collapsingRepeats(_ word: String) -> String {
        word.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
    }

    /// Context favors ordinary words over names. Require independent evidence
    /// from the spelling, sound, or keyboard before comparing probabilities.
    static func plausibleCorrection(of word: String, to candidate: String, suggested: Bool) -> Bool {
        if candidate.contains(" ") || candidate.contains("-") { return false }
        let distance = qwertyDamerauDistance(word, candidate)
        if distance <= 1 { return true }
        if suggested, word.count >= 5, word.last == candidate.last,
           phoneticKey(word) == phoneticKey(candidate), distance <= 2.5 { return true }
        guard word.first == candidate.first else { return false }
        let relativeDistance = distance / Double(word.count)
        if suggested && word.count >= 5 && candidate.hasPrefix(word.prefix(3)) && relativeDistance <= 0.26 { return true }
        if suggested && word.last == candidate.last && relativeDistance <= 0.35 { return true }
        if word.last == candidate.last && relativeDistance <= 0.30, phoneticKey(word) == phoneticKey(candidate) { return true }
        guard word.count >= 8 else { return false }
        if candidate.hasPrefix(word.prefix(3)) && candidate.hasSuffix(word.suffix(4)) { return true }
        return candidate.hasPrefix(word.prefix(2)) && relativeDistance <= 0.22
            && (word.last == candidate.last || candidate.hasPrefix(word.prefix(4)))
    }

    static func isSentenceStart(_ prefix: String) -> Bool {
        guard let last = prefix.last(where: { !$0.isWhitespace || $0.isNewline }) else { return true }
        return last.isNewline || ".!?".contains(last)
    }

    /// Queries Apple's on-device spell-checker (`UITextChecker` / `NSSpellChecker`).
    @MainActor
    static func appleSpellGuesses(for text: String) -> [String: [String]] {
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
            #if os(macOS)
            let rawGuesses = checker.guesses(forWordRange: range, in: text, language: "en_US", inSpellDocumentWithTag: 0) ?? []
            #elseif os(iOS)
            let rawGuesses = checker.guesses(forWordRange: range, in: text, language: "en_US") ?? []
            #else
            let rawGuesses: [String] = []
            #endif
            output[word] = Array(rawGuesses.prefix(5))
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

    static let skippedLowercaseAcronyms: Set<String> = [
        "svg", "api", "cli", "sql", "llm", "llms", "gpu", "gpus", "cpu", "cpus",
        "ram", "ssh", "dns", "tls", "ssl", "url", "urls", "uri", "xml", "yml",
        "yaml", "json", "html", "css", "sdk", "ide", "ota", "ios", "btc", "eth",
        "agi", "fsd", "iam", "aws", "gcp", "ec2", "s3", "cdn", "vpc", "oom",
        "jwt", "rpc", "grpc", "http", "https", "tcp", "udp", "npm", "pip",
        "git", "png", "jpg", "jpeg", "webp", "pdf", "csv", "tsv", "txt", "md",
        "ui", "ux", "qa", "qc", "ci", "cd", "pr", "prs", "kv", "os", "db", "ip",
        "ngl", "tbh", "imo", "imho", "fyi", "btw", "lol", "lmao", "brb", "idk",
        "smh", "irl", "afk", "tldr", "wtf", "omg", "asap", "eta", "eod", "wfh",
        "ooo", "nvm", "thx", "pls", "plz", "rn", "bc", "wdym", "afaik", "iirc",
    ]
}
