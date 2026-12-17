import Accelerate
import CoreML
import Foundation

/// Runs SimplePolish's unified CoreML RoBERTa blended cleanup engine on
/// Apple's Neural Engine (`MLComputeUnits.cpuAndNeuralEngine`).
///
/// Memory design:
/// - The 50,266 × H FP16 word embedding table (H = 768 for base, 1024 for large)
///   is memory-mapped read-only (`mmap`) rather than embedded in the CoreML model,
///   serving both input embedding lookup and word scoring.
/// - Only the Transformer layers, the edit-tag and error-flag outputs, and
///   the word output's dense layer and LayerNorm run inside CoreML.
///   `scripts/training/export_coreml.py` writes the bundle.
final class EditTaggerRunner: @unchecked Sendable {
    static let vocabularySize = 50_266
    static let maxSequenceLength = 128
    static let padPositionOffset = 2
    static let keepLabelId = 1
    static let oovLabelId = 0

    enum RunnerError: LocalizedError {
        case missingAsset(String)
        case invalidEmbeddingTable
        case predictionFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingAsset(let name): "Missing cleanup model asset: \(name)"
            case .invalidEmbeddingTable: "Cleanup model embedding table is invalid."
            case .predictionFailed(let reason): "Cleanup inference failed: \(reason)"
            }
        }
    }

    struct PassOutput {
        let labelLogits: MLMultiArray   // (1, L, 5003)
        let detectLogits: MLMultiArray  // (1, L, 2)
        let wordVectors: MLMultiArray   // (1, L, H)
    }

    private let model: MLModel
    let hiddenSize: Int
    let tokenizer: RoBERTaTokenizer
    let spellingEngine: SpellingEngine
    private let wordEmbeddingsData: Data         // mmap'd 50266 * H * 2 bytes (FP16)
    private let positionEmbeddings: [Float16]    // 514 * H
    private let tokenTypeZero: [Float16]         // H
    private let mlmDecoderBias: [Float]          // 50265
    private let editTags: [String]               // 5003 tags
    private let spellTagId: Int
    private let spellingRanker: SpellingDecision.Ranker
    /// Model passes run since loading, for measuring what a cleanup costs.
    private(set) var forwardPassCount = 0
    private let verbForms: [String: String]      // "word_TAG" -> inflected form

    /// Loads a compiled CoreML bundle directory containing `SimplePolishEditTagger.mlmodelc`
    /// plus its mmap'd embedding tables, tokenizer, edit-tag vocabulary, verb inflections,
    /// and clean English lexicon.
    init(bundleDirectory: URL) throws {
        let modelURL = bundleDirectory.appendingPathComponent("SimplePolishEditTagger.mlmodelc", isDirectory: true)
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw RunnerError.missingAsset("SimplePolishEditTagger.mlmodelc")
        }

        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        self.model = try MLModel(contentsOf: modelURL, configuration: config)

        let vocabURL = bundleDirectory.appendingPathComponent("vocab.json")
        let mergesURL = bundleDirectory.appendingPathComponent("merges.txt")
        self.tokenizer = try RoBERTaTokenizer(vocabURL: vocabURL, mergesURL: mergesURL)

        let lexiconURL = bundleDirectory.appendingPathComponent("lexicon.tsv")
        self.spellingEngine = try SpellingEngine(lexiconURL: lexiconURL)

        let typeData = try Data(contentsOf: bundleDirectory.appendingPathComponent("token_type_zero.fp16"))
        guard typeData.count > 0 && typeData.count % MemoryLayout<Float16>.stride == 0 else {
            throw RunnerError.invalidEmbeddingTable
        }
        let detectedHiddenSize = typeData.count / MemoryLayout<Float16>.stride
        guard detectedHiddenSize == 768 || detectedHiddenSize == 1024 else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.hiddenSize = detectedHiddenSize
        self.tokenTypeZero = typeData.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }

        let rowBytesFP16 = detectedHiddenSize * MemoryLayout<Float16>.stride
        let wordEmbedURL = bundleDirectory.appendingPathComponent("word_embeddings.fp16")
        let mappedWords = try Data(contentsOf: wordEmbedURL, options: .mappedIfSafe)
        let expectedWordBytes = Self.vocabularySize * rowBytesFP16
        guard mappedWords.count == expectedWordBytes else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.wordEmbeddingsData = mappedWords

        let posData = try Data(contentsOf: bundleDirectory.appendingPathComponent("position_embeddings.fp16"))
        guard posData.count >= 2 * rowBytesFP16 && posData.count % rowBytesFP16 == 0 else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.positionEmbeddings = posData.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }

        let biasData = try Data(contentsOf: bundleDirectory.appendingPathComponent("mlm_decoder_bias.fp32"))
        guard biasData.count == 50_265 * MemoryLayout<Float>.stride else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.mlmDecoderBias = biasData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }

        let tagsData = try Data(contentsOf: bundleDirectory.appendingPathComponent("edit_tags.json"))
        guard let tags = try JSONSerialization.jsonObject(with: tagsData) as? [String] else {
            throw RunnerError.missingAsset("edit_tags.json")
        }
        self.editTags = tags
        guard let spellTagId = tags.firstIndex(of: "$SPELL") else {
            throw RunnerError.missingAsset("the $SPELL tag in edit_tags.json")
        }
        self.spellTagId = spellTagId
        self.spellingRanker = try JSONDecoder().decode(
            SpellingDecision.Ranker.self,
            from: Data(contentsOf: bundleDirectory.appendingPathComponent("spelling_ranker.json"))
        )

        self.verbForms = try Self.loadVerbForms(at: bundleDirectory.appendingPathComponent("verb_forms.tsv"))
    }

    // MARK: - Full Blended Cleanup Pipeline

    static func normalizeSmartPunctuation(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    /// Cleans a single paragraph line through all 4 blended stages:
    /// 1) Spelling: words the model tags `$SPELL` or Apple's spell checker flags
    /// 2) MLM Noisy-Channel real-word confusable / QWERTY-slip resolution
    /// 3) Iterative GECToR edit-tagging (grammar, tense, punctuation, fillers)
    /// 4) Mixed-case tech brands & light punctuation spacing polish
    func cleanLine(
        _ line: String,
        appleGuesses: [String: [String]],
        endsText: Bool
    ) throws -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let joined = try joinBrokenWords(in: restoreWrittenNames(in: trimmed))
        var working = try restoreBoundaries(in: joined, appleGuesses: appleGuesses)
        let spellingOutcome = try applySpellingWithSummary(working, appleGuesses: appleGuesses)
        working = spellingOutcome.text
        working = inferNameCasing(in: working)
        working = repairModalVerbs(in: working)
        working = try capitalizePlaceNames(in: working)
        working = try applyConfusableResolution(working, wordErrorProbabilities: spellingOutcome.wordErrorProbabilities)
        let reusedInitialTags = (working == spellingOutcome.originalText) ? spellingOutcome.initialEditTags : nil
        working = try applyGECToREdits(
            working,
            iterations: 4,
            minErrorProbability: Self.stage3MinimumErrorProbability,
            keepBias: 0,
            endsText: endsText,
            initialTags: reusedInitialTags
        )
        working = SpellingEngine.postPolish(working)
        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Stage 1: Spelling (the model's $SPELL tag + Apple's spell checker)

    private static let namePattern = try! NSRegularExpression(pattern: #"\b[A-Za-z]{4,}\b"#)

    private func nameMatches(in source: NSString) -> [NSTextCheckingResult] {
        Self.namePattern.matches(in: source as String, range: NSRange(location: 0, length: source.length))
            .filter { !SpellingEngine.isEmbeddedIdentifier(range: $0.range, in: source) }
    }

    /// Apply the writer's own spelling before an alternative name can win
    /// the spelling search. Leave common words such as "rose" alone.
    private func restoreWrittenNames(in text: String) -> String {
        let source = text as NSString
        let matches = nameMatches(in: source)
        var names: [String: String] = [:]
        for match in matches {
            let word = source.substring(with: match.range)
            let lower = word.lowercased()
            guard word != lower, word != word.uppercased(), spellingEngine.zipfFrequency(lower) == 0 else { continue }
            names[lower] = word
        }
        guard !names.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let word = source.substring(with: match.range)
            if let name = names[word] {
                result.replaceCharacters(in: match.range, with: name)
            }
        }
        return result as String
    }

    /// Infer unseen names only after spelling ordinary words.
    private func inferNameCasing(in text: String) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in nameMatches(in: source).reversed() {
            let word = source.substring(with: match.range)
            guard word == word.lowercased(), !spellingEngine.isCommonWord(word) else { continue }
            let prior = source.substring(to: match.range.location).split(whereSeparator: \.isWhitespace).last
            if let prior, Self.articles.contains(prior.lowercased()) { continue }
            if hasNameSpelling(word) || possessiveName(word) != nil {
                result.replaceCharacters(in: match.range, with: word.capitalized)
            }
        }
        return result as String
    }

    private func hasNameSpelling(_ lower: String) -> Bool {
        tokenizer.encodeCandidate(lower).count > 1 && tokenizer.encodeCandidate(lower.capitalized).count == 1
    }

    private static let placePattern = try! NSRegularExpression(
        pattern: #"\b(?i:in|at|to|near|from|around|outside|through|towards?|visiting|visit|into|on|over|across|and) (?:the )?([A-Za-z][a-z]{2,}) ([A-Za-z][a-z]{2,})\b(?=(?: ([a-z]{3,})\b)?)"#
    )

    // Keep "in Long Beach" from turning into "on Long Beach". An existing
    // "on" can still be corrected to "in" before a city name.
    private static let locationPrepositions: Set<String> = ["in", "from", "to"]

    /// Ordinary nouns can form a proper name together. Check each half with
    /// the other capitalized, without shipping a gazetteer. Limit the number
    /// of extra model passes even for a long list of places.
    private func capitalizePlaceNames(in text: String) throws -> String {
        let source = text as NSString
        let matches = Self.placePattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        var remainingPasses = 10
        for match in matches {
            if remainingPasses == 0 { break }
            let firstRange = match.range(at: 1)
            let secondRange = match.range(at: 2)
            let first = source.substring(with: firstRange)
            let second = source.substring(with: secondRange)
            // A determiner commonly introduces a generic venue. Only extend
            // the place search past it for an explicit geographic feature.
            if source.substring(to: firstRange.location).hasSuffix("the "),
               !Self.geographicNouns.contains(second.lowercased()) { continue }
            guard !SpellingEngine.isEmbeddedIdentifier(range: secondRange, in: source),
                  isPlaceCandidate(first, allowSplit: true), isPlaceCandidate(second) else { continue }
            try Task.checkCancellation()
            let prefix = result.substring(to: firstRange.location)
            let suffix = source.substring(from: NSMaxRange(secondRange))
            let right = try capitalizationMargin(second, before: prefix + first.capitalized + " ", after: suffix,
                                                 remainingPasses: &remainingPasses)
            guard right >= 1.5 else { continue }
            let left = try capitalizationMargin(first, before: prefix, after: " " + second.capitalized + suffix,
                                                remainingPasses: &remainingPasses)
            guard left >= 1.5, left + right >= 9.5 else { continue }
            result.replaceCharacters(in: firstRange, with: first.capitalized)
            result.replaceCharacters(in: secondRange, with: second.capitalized)
            let thirdRange = match.range(at: 3)
            guard thirdRange.location != NSNotFound, !SpellingEngine.isEmbeddedIdentifier(range: thirdRange, in: source) else { continue }
            let third = source.substring(with: thirdRange)
            guard isPlaceCandidate(third) else { continue }
            let margin = try capitalizationMargin(third, before: result.substring(to: thirdRange.location),
                                                  after: source.substring(from: NSMaxRange(thirdRange)),
                                                  remainingPasses: &remainingPasses)
            if margin >= 5 { result.replaceCharacters(in: thirdRange, with: third.capitalized) }
        }
        return result as String
    }

    private func isPlaceCandidate(_ word: String, allowSplit: Bool = false) -> Bool {
        let lower = word.lowercased()
        guard !Self.highFrequencyFunctionWords.contains(lower), !Self.grammarWords.contains(lower),
              !Self.people.contains(lower), !Self.fixedMeaning.contains(lower),
              !SpellingEngine.uppercasedTechAcronyms.contains(lower),
              tokenizer.encodeCandidate(word.capitalized).count == 1 else { return false }
        return word == word.capitalized || tokenizer.encodeCandidate(lower).count <= (allowSplit ? 4 : 1)
    }

    private func capitalizationMargin(_ word: String, before: String, after: String, remainingPasses: inout Int) throws -> Double {
        if word == word.capitalized {
            return tokenizer.encodeCandidate(word.lowercased()).count > 1 ? 8 : 5
        }
        // One pass compares single-token variants; a split lowercase word
        // needs one additional prediction for each of its pieces.
        let pieces = tokenizer.encodeCandidate(word).count
        let passes = pieces == 1 ? 1 : 1 + pieces
        guard passes <= remainingPasses else { return 0 }
        remainingPasses -= passes
        let scores = try scoreCandidatesInContext(
            prefix: before, suffix: after, candidates: [word, word.capitalized], needsAbsoluteLogProb: false
        )
        guard let title = scores[word.capitalized], let lower = scores[word] else { return 0 }
        return title - lower
    }

    private func possessiveName(_ lower: String) -> String? {
        guard lower.count >= 5, lower.hasSuffix("s"), !lower.hasSuffix("ss"),
              !lower.contains("'"), !hasNameSpelling(lower) else { return nil }
        let stem = String(lower.dropLast())
        guard hasNameSpelling(stem) else { return nil }
        return stem.capitalized + "'s"
    }

    private static let lowercaseWord = try! NSRegularExpression(pattern: #"\b[a-z]+\b"#)

    private func joinBrokenWords(in text: String) throws -> String {
        let source = text as NSString
        let matches = Self.lowercaseWord.matches(in: text, range: NSRange(location: 0, length: source.length))
        let result = NSMutableString(string: text)
        var rightBoundary = source.length
        var remaining = 4
        for (first, second) in zip(matches, matches.dropFirst()).reversed() {
            let range = NSUnionRange(first.range, second.range)
            guard NSMaxRange(range) <= rightBoundary, (6...20).contains(range.length),
                  NSMaxRange(first.range) + 1 == second.range.location,
                  source.character(at: NSMaxRange(first.range)) == 32,
                  !SpellingEngine.isEmbeddedIdentifier(range: range, in: source, excludeApostrophes: true)
            else { continue }
            let left = source.substring(with: first.range)
            let right = source.substring(with: second.range)
            let joined = left + right
            let noun = joined.hasSuffix("s") ? String(joined.dropLast()) : joined
            // "sunglasses" has no singular in the word list.
            let listed = spellingEngine.zipfFrequency(noun) > 0 || spellingEngine.zipfFrequency(joined) > 0
            let compound = min(left.count, right.count) >= 3 && listed
                && max(spellingEngine.zipfFrequency(left), spellingEngine.zipfFrequency(right)) < 5.5
            let timeWord = left == "to" && ["day", "night", "morrow"].contains(right)
            let fragment = spellingEngine.isCommonWord(joined) && spellingEngine.zipfFrequency(joined) >= 4
                && min(spellingEngine.zipfFrequency(left), spellingEngine.zipfFrequency(right)) < 3.6
            guard !Self.fixedMeaning.contains(left), !Self.fixedMeaning.contains(right),
                  SpellingEngine.missingApostropheContractions[joined] == nil,
                  compound || fragment || timeWord else { continue }
            try Task.checkCancellation()
            let original = source.substring(with: range)
            let scores = try scoreCandidatesInContext(prefix: source.substring(to: range.location),
                suffix: source.substring(from: NSMaxRange(range)), candidates: [original, joined])
            if let merged = scores[joined], let separate = scores[original],
               merged > (compound ? -11 : -6), merged - separate > (timeWord ? 5 : compound ? 0.9 : 8) {
                result.replaceCharacters(in: range, with: joined)
                rightBoundary = range.location
            }
            remaining -= 1
            if remaining == 0 { break }
        }
        return result as String
    }

    /// Puts back a missing space, or a possessive's apostrophe, where the
    /// sentence prefers it. No single model tag does either.
    private func restoreBoundaries(in text: String, appleGuesses: [String: [String]]) throws -> String {
        let current = NSMutableString(string: text)
        let splits = spellingEngine.missingSpaces(in: text, appleMap: appleGuesses).map { ($0.word, $0.split, false) }
        let possessives = spellingEngine.missingPossessives(in: text, appleMap: appleGuesses).map { ($0.word, $0.possessive, true) }
        for (word, replacement, possessive) in splits + possessives {
            let regex = try NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b")
            var searchStart = 0
            while searchStart < current.length {
                try Task.checkCancellation()
                let searchRange = NSRange(location: searchStart, length: current.length - searchStart)
                guard let match = regex.firstMatch(in: current as String, range: searchRange) else { break }
                searchStart = NSMaxRange(match.range)
                if SpellingEngine.isEmbeddedIdentifier(range: match.range, in: current, excludeApostrophes: true) { continue }
                let prefix = current.substring(to: match.range.location)
                let suffix = current.substring(from: searchStart)
                if possessive {
                    // Something must follow for it to be owned.
                    guard suffix.first == " ", suffix.dropFirst().first?.isLowercase == true else { continue }
                    let scores = try scoreCandidatesInContext(prefix: prefix, suffix: suffix, candidates: [replacement, word])
                    guard let corrected = scores[replacement], let unchanged = scores[word], corrected > unchanged + 1 else { continue }
                } else {
                    guard try prefersSplit(original: word, split: replacement, prefix: prefix, suffix: suffix,
                                           appleGuesses: appleGuesses[word] ?? []) else { continue }
                }
                current.replaceCharacters(in: match.range, with: replacement)
                searchStart = match.range.location + replacement.utf16.count
            }
        }
        return current as String
    }

    private func prefersSplit(
        original: String,
        split: String,
        prefix: String,
        suffix: String,
        appleGuesses: [String]
    ) throws -> Bool {
        let lower = original.lowercased()
        let startsUpper = original.first?.isUppercase == true
        var singleWordAlternatives: [String] = []
        var seenAlternatives: Set<String> = [lower]
        for guess in appleGuesses where !guess.contains(" ") {
            let guessLower = guess.lowercased()
            guard seenAlternatives.insert(guessLower).inserted else { continue }
            singleWordAlternatives.append(guess)
            if singleWordAlternatives.count == 2 { break }
        }
        for word in spellingEngine.keyboardAndPhoneticCandidates(for: lower) {
            guard seenAlternatives.insert(word.lowercased()).inserted else { continue }
            let cased = startsUpper && prefix.isEmpty ? word.prefix(1).uppercased() + word.dropFirst() : word
            singleWordAlternatives.append(cased)
            if singleWordAlternatives.count == 4 { break }
        }
        let scores = try scoreCandidatesInContext(
            prefix: prefix, suffix: suffix, candidates: [original, split] + singleWordAlternatives
        )
        guard let separated = scores[split], separated > -9 else { return false }
        for alternative in singleWordAlternatives {
            if let alternativeScore = scores[alternative], alternativeScore >= separated - 0.5 {
                return false
            }
        }
        guard let joined = scores[original] else { return true }
        let extraPieces = tokenizer.encodeCandidate(original).count - tokenizer.encodeCandidate(split).count
        let minimum = split.split(separator: " ").allSatisfy { $0.count >= 4 } ? 4.0 : 2.0
        return separated - joined > minimum + Double(max(extraPieces, 0)) * 2
    }

    /// How many of the model's likeliest words are candidates for a looked-at word.
    private static let modelCandidateCount = 100
    /// A word is also looked at when the model gives it at least this chance of being misspelled.
    private static let lookAtSpellChance = 0.03
    /// A candidate longer than this many vocabulary pieces isn't scored against the blanked-out word.
    private static let longestBlankedCandidate = 6
    /// How many candidates are put into the sentence for a model pass each.
    private static let triedInPlace = 8
    /// How many words of one chunk (at most 108 pieces) are looked at. No tuning-set
    /// sentence has more than 5; this bounds the cost of text that isn't English.
    private static let mostWordsLookedAt = 12

    private static let mistakenForContractions: Set<String> = ["their", "there", "your", "its", "were", "whose"]
    private static let contractionEndings: Set<String> = ["n't", "'re", "'ve", "'ll", "'d", "'m"]
    private static let contractionPieces = contractionEndings.union(["'s"])
    private static let calendarWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december",
    ]

    /// What one model pass says at each word's first piece.
    private struct WordReadings {
        /// Log-probabilities of the `$SPELL` and `$KEEP` tags, of the error flag and of no error.
        var spellTag: [Double] = []
        var keepTag: [Double] = []
        var error: [Double] = []
        var noError: [Double] = []
        var taggedSpell: [Bool] = []
    }

    private func readings(of output: PassOutput, at positions: [Int], tagsAt wanted: Set<Int>? = nil) throws -> WordReadings {
        var readings = WordReadings()
        for (index, position) in positions.enumerated() {
            let flags = Self.logProbabilities(try Self.row(of: output.detectLogits, at: position))
            readings.noError.append(Double(flags[0]))
            readings.error.append(Double(flags[1]))
            guard wanted?.contains(index) != false else {
                readings.spellTag.append(0)
                readings.keepTag.append(0)
                readings.taggedSpell.append(false)
                continue
            }
            let tags = Self.logProbabilities(try Self.row(of: output.labelLogits, at: position))
            readings.spellTag.append(Double(tags[spellTagId]))
            readings.keepTag.append(Double(tags[Self.keepLabelId]))
            readings.taggedSpell.append(tags.indices.max { tags[$0] < tags[$1] } == spellTagId)
        }
        return readings
    }

    private static func logProbabilities(_ scores: [Float]) -> [Float] {
        let highest = scores.max() ?? 0
        var sum = 0.0
        for score in scores { sum += exp(Double(score - highest)) }
        let total = highest + Float(log(sum))
        return scores.map { $0 - total }
    }

    private struct DecodedEdit {
        let tag: String
        let probability: Float
    }

    private struct SpellingStageOutcome {
        let originalText: String
        let text: String
        let wordErrorProbabilities: [String: Double]
        let initialEditTags: [DecodedEdit]?
    }

    /// Decides every word the model tags `$SPELL` or gives some chance of
    /// being misspelled, or Apple flags, as `features` in
    /// `scripts/training/combine.py` and `scripts/training/ranker_experiment.py`
    /// do. `appleGuesses` maps each word Apple flags to its guesses, best first.
    func applySpelling(_ text: String, appleGuesses: [String: [String]], pruneInPlace: Bool = true) throws -> String {
        try applySpellingWithSummary(text, appleGuesses: appleGuesses, pruneInPlace: pruneInPlace, computeInitialTags: false).text
    }

    private func applySpellingWithSummary(
        _ text: String,
        appleGuesses: [String: [String]],
        pruneInPlace: Bool = true,
        computeInitialTags: Bool = true
    ) throws -> SpellingStageOutcome {
        var words = ["$START"] + RoBERTaTokenizer.tokenizeGECToRLine(text)
        let summary = try spellingDecisionsWithSummary(
            for: words,
            appleGuesses: appleGuesses,
            pruneInPlace: pruneInPlace,
            computeInitialTags: computeInitialTags
        )
        var changed = false
        var wordErrorProbabilities = summary.wordErrorProbabilities
        for (index, decision) in summary.decisions {
            if let replacement = decision.replacement(ranker: spellingRanker) {
                words[index] = replacement
                changed = true
                // Ensure Stage 2 checks any spelling-edited word and its immediate neighbors.
                wordErrorProbabilities[replacement.lowercased()] = 1.0
                if index > 1 { wordErrorProbabilities[words[index - 1].lowercased()] = 1.0 }
                if index + 1 < words.count { wordErrorProbabilities[words[index + 1].lowercased()] = 1.0 }
            }
        }
        let resultText = changed ? RoBERTaTokenizer.detokenizeGECToRLine(Array(words.dropFirst())) : text
        return SpellingStageOutcome(
            originalText: text,
            text: resultText,
            wordErrorProbabilities: wordErrorProbabilities,
            initialEditTags: changed ? nil : summary.initialEditTags
        )
    }

    /// Runs the spelling stage once and returns both the cleaned line and each
    /// looked-at word's candidates, numbers, and scores (unpruned top-8 in-place).
    func applySpellingWithReport(
        _ text: String,
        appleGuesses: [String: [String]]
    ) throws -> (text: String, report: [[String: Any]]) {
        var words = ["$START"] + RoBERTaTokenizer.tokenizeGECToRLine(text)
        let decisions = try spellingDecisionsWithSummary(
            for: words,
            appleGuesses: appleGuesses,
            pruneInPlace: false,
            computeInitialTags: false
        ).decisions
        var changed = false
        var report: [[String: Any]] = []
        report.reserveCapacity(decisions.count)
        for (index, decision) in decisions {
            if let replacement = decision.replacement(ranker: spellingRanker) {
                words[index] = replacement
                changed = true
            }
            let candidates = decision.scores(ranker: spellingRanker).enumerated().map { rank, scored in
                ["word": scored.candidate.word, "numbers": decision.numbers(for: scored.candidate, rank: rank),
                 "score": scored.score] as [String: Any]
            }
            report.append(["word": index, "typed": decision.typed, "candidates": candidates])
        }
        let cleaned = changed ? RoBERTaTokenizer.detokenizeGECToRLine(Array(words.dropFirst())) : text
        return (cleaned, report)
    }

    /// Each looked-at word's candidates with the numbers the network scores and its score,
    /// in the form `ranker_experiment.py score` writes, to compare the two.
    func spellingCandidateReport(_ text: String, appleGuesses: [String: [String]]) throws -> [[String: Any]] {
        try applySpellingWithReport(text, appleGuesses: appleGuesses).report
    }

    /// Every looked-at word of `words` (which start with `$START`), with its
    /// candidates and what the model says of each.
    func spellingDecisions(for words: [String], appleGuesses flagged: [String: [String]]) throws -> [(index: Int, decision: SpellingDecision)] {
        try spellingDecisionsWithSummary(
            for: words,
            appleGuesses: flagged,
            pruneInPlace: true,
            computeInitialTags: false
        ).decisions
    }

    private func spellingDecisionsWithSummary(
        for words: [String],
        appleGuesses flagged: [String: [String]],
        pruneInPlace: Bool,
        computeInitialTags: Bool
    ) throws -> (decisions: [(index: Int, decision: SpellingDecision)], wordErrorProbabilities: [String: Double], initialEditTags: [DecodedEdit]?) {
        // Apple may flag one part of a hyphenated word; the model sees the whole of it.
        var appleGuesses = flagged
        for whole in words where whole.contains("-") {
            for part in whole.components(separatedBy: "-") {
                guard appleGuesses[whole] == nil, let guesses = appleGuesses[part], let range = whole.range(of: part) else { continue }
                appleGuesses[whole] = guesses.filter { !$0.contains(" ") }.map { whole.replacingCharacters(in: range, with: $0) }
            }
        }
        let encoded = tokenizer.encodeGECToRWords(words, maxLength: Self.maxSequenceLength)
        let starts = encoded.wordStartIndices
        var wordVectors: [[Float]] = []
        var looked: [Int] = []
        // Apple's guesses for a word as they stood when the word was reached.
        var guessesAt: [Int: [String]] = [:]
        var readings = WordReadings()
        var wordErrorProbabilities: [String: Double] = [:]
        var initialEditTags: [DecodedEdit]?
        try autoreleasepool {
            let output = try runForwardPass(tokenIds: encoded.tokenIds)
            readings = try self.readings(of: output, at: starts)
            if computeInitialTags && starts.count == words.count {
                initialEditTags = try decodeEditTags(
                    output: output,
                    words: words,
                    wordStartIndices: starts,
                    minErrorProbability: Self.stage3MinimumErrorProbability,
                    keepBias: 0
                )
            }
            for index in starts.indices.dropFirst() {
                let errorProbability = exp(readings.error[index])
                let lowerWord = words[index].lowercased()
                wordErrorProbabilities[lowerWord] = max(wordErrorProbabilities[lowerWord] ?? 0, errorProbability)
                if index + 1 < starts.count, Self.contractionPieces.contains(words[index + 1].lowercased()) {
                    let combined = lowerWord + words[index + 1].lowercased()
                    let combinedError = max(errorProbability, exp(readings.error[index + 1]))
                    wordErrorProbabilities[combined] = max(wordErrorProbabilities[combined] ?? 0, combinedError)
                }
            }
            for index in starts.indices.dropFirst() {
                let typed = words[index]
                // A capitalized word inside a sentence is probably a name, which no dictionary
                // lists: Apple's flag alone is no reason to look at it unless the model also
                // gives it at least a small chance of being misspelled, or Apple reads it as a
                // weekday or a month.
                let startsSentence = index <= 1 || ".?!\"“:-".contains(words[index - 1].last ?? " ")
                if let guesses = appleGuesses[typed], typed.first?.isUppercase == true, !startsSentence,
                   readings.spellTag[index] < log(0.01),
                   !guesses.contains(where: { Self.calendarWords.contains($0.lowercased()) }) {
                    appleGuesses[typed] = nil
                }
                // The word may be a contraction typed without its apostrophe ("Your going").
                // The spelling stage can't write one, so the stage after it decides these.
                if Self.mistakenForContractions.contains(typed.lowercased()) { continue }
                // A contraction Apple accepts is spelled right ("you're", "ain't"). Whether it
                // is the wrong word ("you're mother") is also for the stage after.
                if index + 1 < words.count, Self.contractionEndings.contains(words[index + 1].lowercased()),
                   appleGuesses[typed + words[index + 1]] == nil { continue }
                // So is a word that may be a possessive typed without its apostrophe ("my sisters passport").
                let before = words[1..<index].joined(separator: " ") + " "
                let after = " " + words[(index + 1)...].joined(separator: " ")
                if typed == typed.lowercased() ? spellingEngine.singularPossessive(typed, before: before, after: after) != nil
                    : possessiveName(typed.lowercased()) != nil { continue }
                // A literal's marker stands for a link, an address or code. Rewriting one
                // would make the whole cleanup fail when the literals are put back.
                if PolishLiterals.containsMarker(typed) { continue }
                guard readings.taggedSpell[index] || appleGuesses[typed] != nil
                        || (readings.spellTag[index] > log(Self.lookAtSpellChance)
                            && SpellingEngine.isSpellCheckableToken(typed)) else { continue }
                guessesAt[index] = appleGuesses[typed]
                looked.append(index)
            }
            // Text that isn't English can have every word looked at, each costing a
            // 200 KB row of scores and up to 14 model passes. Keep the words with the
            // strongest evidence: the model's tag, then Apple's flag, then the model's chance.
            if looked.count > Self.mostWordsLookedAt {
                func evidence(_ index: Int) -> (Int, Int, Double) {
                    (readings.taggedSpell[index] ? 1 : 0, guessesAt[index] != nil ? 1 : 0, readings.spellTag[index])
                }
                looked = Array(looked.sorted { evidence($0) > evidence($1) }.prefix(Self.mostWordsLookedAt)).sorted()
            }
            wordVectors = try looked.map { try Self.row(of: output.wordVectors, at: starts[$0]) }
        }
        guard !looked.isEmpty else { return ([], wordErrorProbabilities, initialEditTags) }
        let noErrorEverywhere = readings.noError.reduce(0, +)
        var scoreRows = wordLogProbabilities(wordVectors)

        var decisions: [(index: Int, decision: SpellingDecision)] = []
        for (number, index) in looked.enumerated() {
            try Task.checkCancellation()
            let typed = words[index]
            // This word's row is let go once the word is decided.
            let scores = scoreRows[number]
            scoreRows[number] = []
            let ownPieces = tokenizer.encodeCandidate(typed)
            var decision = SpellingDecision(
                typed: typed, taggedByModel: readings.taggedSpell[index], flaggedByApple: guessesAt[index] != nil,
                spellTag: readings.spellTag[index], errorFlag: readings.error[index], keepTag: readings.keepTag[index],
                noErrorElsewhere: noErrorEverywhere - readings.noError[index],
                typedWordScore: ownPieces.count == 1 ? Double(scores[ownPieces[0]]) : nil,
                common: spellingEngine.listedFrequency(typed.lowercased())
            )
            func score(of word: String) -> Double? {
                let pieces = tokenizer.encodeCandidate(word)
                return pieces.count == 1 ? Double(scores[pieces[0]]) : nil
            }
            for identifier in Self.likeliest(Self.modelCandidateCount, in: scores) {
                guard let word = tokenizer.wholeWord(for: identifier) else { continue }
                decision.addModelWord(word, score: Double(scores[identifier]))
            }
            for (rank, guess) in (guessesAt[index] ?? []).enumerated() {
                decision.addAppleGuess(guess, rank: rank, score: score(of: guess))
            }
            let lower = typed.lowercased()
            if lower.isAllLetters, lower.unicodeScalars.count <= 20 {
                for word in spellingEngine.nearbyWords(lower)
                where !decision.contains(word) && SpellingDecision.likeness(lower, word) >= 0.6 {
                    decision.addNearbyWord(word, score: score(of: word))
                }
                for word in spellingEngine.keyboardAndPhoneticCandidates(for: lower) where !decision.contains(word) {
                    decision.addNearbyWord(word, score: score(of: word))
                }
            } else if lower.contains("-"), lower.unicodeScalars.count <= 30 {
                let parts = lower.components(separatedBy: "-")
                if parts.count == 2, parts.allSatisfy({ $0.isAllLetters }) {
                    for (partIndex, part) in parts.enumerated() where spellingEngine.listedFrequency(part) == nil {
                        var replacements: [String] = []
                        var seenParts = Set<String>()
                        for word in spellingEngine.keyboardAndPhoneticCandidates(for: part)
                        where seenParts.insert(word).inserted {
                            replacements.append(word)
                        }
                        let rankedNearby = spellingEngine.nearbyWords(part)
                            .filter { SpellingDecision.likeness(part, $0) >= 0.6 }
                            .sorted { SpellingDecision.likeness(part, $0) > SpellingDecision.likeness(part, $1) }
                        for word in rankedNearby where seenParts.insert(word).inserted {
                            replacements.append(word)
                        }
                        for replacement in replacements.prefix(16) {
                            let combined = partIndex == 0 ? "\(replacement)-\(parts[1])" : "\(parts[0])-\(replacement)"
                            if !decision.contains(combined) {
                                decision.addNearbyWord(combined, score: score(of: combined))
                            }
                        }
                    }
                }
            } else {
                for word in spellingEngine.digitSlipCandidates(for: lower) where !decision.contains(word) {
                    decision.addNearbyWord(word, score: score(of: word))
                }
            }
            let hasFollowingContractionPiece = index + 1 < words.count && Self.contractionPieces.contains(words[index + 1].lowercased())
            if !hasFollowingContractionPiece && (guessesAt[index] != nil || readings.taggedSpell[index] || lower.contains("'")) {
                for word in spellingEngine.nearbyContractions(for: lower) where !decision.contains(word) {
                    decision.addNearbyWord(word, score: score(of: word))
                }
            }

            // How well each candidate fits the sentence with the typed word blanked out.
            // This also scores words longer than one vocabulary piece.
            let span = starts[index]..<(index + 1 < starts.count ? starts[index + 1] : encoded.tokenIds.count - 1)
            var byLength: [Int: [(word: String, pieces: [Int])]] = [:]
            for word in decision.candidates.map(\.word) + [typed] {
                let pieces = tokenizer.encodeCandidate(word)
                if (1...Self.longestBlankedCandidate).contains(pieces.count) {
                    byLength[pieces.count, default: []].append((word, pieces))
                }
            }
            var blanks: [String: SpellingDecision.Blank] = [:]
            var blankVectors: [[Float]] = []
            var blankLengths: [Int] = []
            for length in byLength.keys.sorted() {
                let blanked = Array(encoded.tokenIds[..<span.lowerBound]) + [Int](repeating: tokenizer.maskTokenId, count: length)
                    + Array(encoded.tokenIds[span.upperBound...])
                guard blanked.count <= Self.maxSequenceLength else { continue }
                try autoreleasepool {
                    let output = try runForwardPass(tokenIds: blanked)
                    for offset in 0..<length {
                        blankVectors.append(try Self.row(of: output.wordVectors, at: span.lowerBound + offset))
                    }
                }
                blankLengths.append(length)
            }
            let filled = blankVectors.isEmpty ? [] : wordLogProbabilities(blankVectors)
            var first = 0
            for length in blankLengths {
                for candidate in byLength[length]! {
                    let total = candidate.pieces.enumerated().reduce(0.0) { $0 + Double(filled[first + $1.offset][$1.element]) }
                    blanks[candidate.word] = SpellingDecision.Blank(score: total / Double(length), pieces: length)
                }
                first += length
            }
            decision.blank = blanks[typed]
            for candidateIndex in decision.candidates.indices {
                decision.update(candidateIndex) { candidate in
                    candidate.likeness = SpellingDecision.likeness(typed, candidate.word)
                    candidate.common = spellingEngine.listedFrequency(candidate.word.lowercased())
                    candidate.blank = blanks[candidate.word]
                }
            }

            // Put the likeliest candidates (chosen by the Stage-1 pre-ranker) into the
            // sentence and ask the model whether the word, and the sentence around it,
            // now look right. If a single Stage-1 clear winner fails confirmation, fall
            // back to the remaining top candidates so real fixes aren't lost.
            func evaluateInPlace(_ candidateIndex: Int) throws {
                var swapped = words
                swapped[index] = SpellingDecision.capitalized(decision.candidates[candidateIndex].word, like: typed)
                let again = tokenizer.encodeGECToRWords(swapped, maxLength: Self.maxSequenceLength)
                guard again.wordStartIndices.count > index else { return }
                try autoreleasepool {
                    let swappedReadings = try self.readings(of: runForwardPass(tokenIds: again.tokenIds),
                                                            at: again.wordStartIndices, tagsAt: [index])
                    decision.update(candidateIndex) { candidate in
                        candidate.inPlace = SpellingDecision.InPlace(
                            keepTag: swappedReadings.keepTag[index], noError: swappedReadings.noError[index],
                            noErrorElsewhere: swappedReadings.noError.reduce(0, +) - swappedReadings.noError[index]
                        )
                    }
                }
            }
            let plan = decision.inPlaceCandidatePlan(using: spellingRanker, most: Self.triedInPlace, prune: pruneInPlace)
            for candidateIndex in plan.primary {
                try evaluateInPlace(candidateIndex)
            }
            if pruneInPlace, !plan.fallback.isEmpty, let topIndex = plan.primary.first {
                let topRank = decision.rankOfCandidate(at: topIndex)
                let topScore = spellingRanker.score(decision.numbers(for: decision.candidates[topIndex], rank: topRank))
                if topScore <= spellingRanker.bar {
                    for candidateIndex in plan.fallback {
                        try evaluateInPlace(candidateIndex)
                    }
                }
            }
            decisions.append((index, decision))
        }
        return (decisions, wordErrorProbabilities, initialEditTags)
    }

    /// The positions of the `count` largest values, largest first.
    private static func likeliest(_ count: Int, in scores: [Float]) -> [Int] {
        var best: [Int] = []
        best.reserveCapacity(count + 1)
        for (index, score) in scores.enumerated() {
            if best.count == count, score <= scores[best[count - 1]] { continue }
            let place = best.firstIndex { scores[$0] < score } ?? best.count
            best.insert(index, at: place)
            if best.count > count { best.removeLast() }
        }
        return best
    }

    // MARK: - Stage 2: Noisy-Channel Real-Word Confusable Resolution

    private static let modalPattern = try! NSRegularExpression(
        pattern: #"\b(?:could|would|should|might|must)(?:n't)?\s+(of)\s+([a-z]+)\b"#, options: .caseInsensitive
    )

    private func repairModalVerbs(in text: String) -> String {
        let source = text as NSString
        let matches = Self.modalPattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let verb = source.substring(with: match.range(at: 2)).lowercased()
            guard verb == "been" || verbForms["\(verb)_VBN_VB"] != nil else { continue }
            result.replaceCharacters(in: match.range(at: 1), with: "have")
        }
        return result as String
    }

    private static let highFrequencyFunctionWords: Set<String> = [
        "of", "or", "off", "for", "an", "and", "in", "on", "it", "is", "if",
        "the", "they", "them", "then", "that", "to", "too", "two", "no", "know",
        "was", "were", "where", "what", "when", "with", "be", "by", "at", "as",
    ]

    private static let fixedMeaning: Set<String> = [
        "no", "not", "n't", "never", "neither", "nor", "without", "only", "always",
        "must", "may", "might", "can", "could", "will", "would", "shall", "should",
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    ]

    private static func allowsConfusion(from word: String, to alternative: String) -> Bool {
        if fixedMeaning.contains(word) || fixedMeaning.contains(alternative) { return false }
        // Don't turn a choice into a purpose, a condition into a statement,
        // or a list into a location just because that phrase is more common.
        switch word {
        case "or": return alternative == "of"
        case "and": return alternative == "an"
        case "in": return alternative != "is" && alternative != "it"
        case "it", "if", "fewer", "we're": return false
        default: return true
        }
    }

    /// Ultra-frequent function words whose Stage-2 confusable re-masking is gated by Stage 1's error probability.
    private static let gatedFunctionWords: Set<String> = [
        "of", "or", "for", "an", "and", "in", "on", "it", "is", "if",
        "the", "they", "them", "that", "to", "was", "what", "when", "with", "be", "by", "at", "as",
    ]
    /// Minimum Stage-1 error probability required before Stage 2 re-masks ultra-frequent function words or broad QWERTY `extraChecks`.
    private static let stage2ErrorGate = 0.008

    private static let englishWord = try! NSRegularExpression(pattern: #"\b[A-Za-z]+(?:'[A-Za-z]+)?\b"#)

    private func applyConfusableResolution(_ text: String, wordErrorProbabilities: [String: Double] = [:]) throws -> String {
        let current = NSMutableString(string: text)
        let matches = Self.englishWord.matches(in: text, range: NSRange(location: 0, length: current.length))
        var lengthChange = 0
        var replacements = 0
        var extraChecks = 16
        for match in matches {
            try Task.checkCancellation()
            let range = NSRange(location: match.range.location + lengthChange, length: match.range.length)
            if SpellingEngine.isEmbeddedIdentifier(range: range, in: current) { continue }
            let word = current.substring(with: range)
            if word.dropFirst().contains(where: \.isUppercase) { continue }
            let wordErrorProbability = wordErrorProbabilities[word.lowercased()] ?? 1.0
            guard let replacement = try contextualReplacement(
                for: word,
                prefix: current.substring(to: range.location),
                suffix: current.substring(from: NSMaxRange(range)),
                wordErrorProbability: wordErrorProbability,
                extraChecks: &extraChecks
            ) else { continue }
            current.replaceCharacters(in: range, with: replacement)
            lengthChange += replacement.utf16.count - range.length
            replacements += 1
            if replacements == 8 { break }
        }
        return current as String
    }

    private func contextualReplacement(
        for word: String,
        prefix: String,
        suffix: String,
        wordErrorProbability: Double,
        extraChecks: inout Int
    ) throws -> String? {
        let lower = word.lowercased()
        let title = word.first?.isUppercase == true
        if lower == "it's", suffix.hasPrefix(" been ") { return nil }
        // "its" never comes before an article; "it's an allergic reaction" is right as typed.
        if lower == "it's", suffix.range(of: #"^ (?:a|an|the) \p{L}"#, options: .regularExpression) != nil { return nil }
        let possessive = title ? possessiveName(lower) : spellingEngine.singularPossessive(word, before: prefix, after: suffix)
        if title && !SpellingEngine.isSentenceStart(prefix) && possessive == nil { return nil }
        if Self.locationPrepositions.contains(lower),
           suffix.range(of: #"^\s+[A-Z]\p{L}+\s+[A-Z]\p{L}+"#, options: .regularExpression) != nil { return nil }
        if title, possessive != nil {
            let paired = prefix.range(of: #"\b[A-Z][a-z]+'s (?:[a-z]+ ){0,3}(?:or|and) $"#, options: .regularExpression) != nil
            guard paired || (suffix.first?.isWhitespace == true && suffix.first(where: { !$0.isWhitespace })?.isLowercase == true) else { return nil }
            if let prior = prefix.split(whereSeparator: \.isWhitespace).last,
               Self.fixedMeaning.contains(prior.lowercased()) || prior.last?.isNumber == true { return nil }
        }
        let skipGatedFunctionGroup = Self.gatedFunctionWords.contains(lower) && wordErrorProbability < Self.stage2ErrorGate
        let group = contextualGroup(lower, prefix: prefix, suffix: suffix, includeConfusableMap: !skipGatedFunctionGroup)
        var choices = group.filter { Self.allowsConfusion(from: lower, to: $0) }
        if let exception = Self.exceptionalConfusion(word, prefix: prefix, suffix: suffix) {
            choices.append(exception)
        }
        if let possessive { choices.append(possessive) }
        if !title, let plural = spellingEngine.countedPlural(word, before: prefix, after: suffix) {
            choices.append(plural)
        }
        if extraChecks > 0, word == lower, !Self.fixedMeaning.contains(lower), !lower.contains("'") {
            let rawCandidates: [String]
            if wordErrorProbability >= Self.stage2ErrorGate {
                rawCandidates = spellingEngine.contextualAlternatives(for: lower)
            } else if !Self.gatedFunctionWords.contains(lower), spellingEngine.zipfFrequency(lower) < 5.6 {
                rawCandidates = SpellingEngine.soundAlikesFor(lower)
            } else {
                rawCandidates = []
            }
            let similar = rawCandidates.filter {
                !group.contains($0) && Self.allowsConfusion(from: lower, to: $0)
                    && (SpellingEngine.soundPair(lower, $0) || tokenizer.encodeCandidate($0).count == 1)
            }
            if !similar.isEmpty { extraChecks -= 1 }
            choices += similar
        }
        guard !choices.isEmpty else { return nil }
        let display = choices.map { title ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }
        let scores = try scoreCandidatesInContext(prefix: prefix, suffix: suffix, candidates: [word] + display,
                                                  needsAbsoluteLogProb: false)
        return bestAlternative(for: word, choices: display, scores: scores, group: group,
                               possessive: possessive, prefix: prefix, suffix: suffix)
    }

    private func contextualGroup(_ lower: String, prefix: String, suffix: String, includeConfusableMap: Bool = true) -> [String] {
        var group = includeConfusableMap ? (SpellingEngine.confusableMap[lower] ?? []) : []
        if lower == "ill", suffix.first == " ", SpellingEngine.isSentenceStart(prefix),
           let verb = suffix.split(whereSeparator: { !$0.isLetter }).first,
           !Self.fixedMeaning.contains(String(verb)), verb == "be" || verbForms["\(verb)_VB_VBZ"] != nil {
            group.append("I'll")
        }
        // "Saw" can be a base verb in its own right, not just the past of "see".
        if let base = verbForms["\(lower)_VBD_VB"],
           verbForms["\(lower)_VB_VBZ"] == nil,
           prefix.range(of: #"\bdid(?:n't)? (?:you|he|she|it|we|they|i) (?:not )?$"#,
                        options: [.caseInsensitive, .regularExpression]) != nil {
            group.append(base)
        }
        if let participle = verbForms["\(lower)_VBD_VBN"], participle != lower,
           prefix.range(of: #"(?i)\b(?:have|has|had)(?: not)? $"#, options: .regularExpression) != nil {
            group.append(participle)
        }
        if let base = verbForms["\(lower)_VBZ_VB"],
           prefix.range(of: #"(?i)\b(?:both|these|those|several|many) [a-z]+s $"#, options: .regularExpression) != nil {
            group.append(base)
        }
        if let agreement = Self.pluralAgreement(lower, prefix: prefix, suffix: suffix) { group.append(agreement) }
        if lower == "everyday", !prefix.isEmpty { group.append("every day") }
        if Self.geographicNouns.contains(lower),
           prefix.range(of: #"\b[A-Z][a-z]{2,} $"#, options: .regularExpression) != nil {
            group.append(lower.capitalized)
        }
        return group
    }

    private static let geographicNouns: Set<String> = [
        "river", "lake", "bay", "strait", "ocean", "falls", "mountains", "islands", "canal", "peninsula",
        "harbour", "harbor", "island",
    ]

    private static func exceptionalConfusion(_ word: String, prefix: String, suffix: String) -> String? {
        // A number followed by a measured amount must never become an
        // intensifier. Allow only a predicate followed by an infinitive.
        if word == "two", prefix.range(of: #"\b(?:is|was|seems?|looks?)(?: still)? $"#, options: .regularExpression) != nil,
           suffix.range(of: #"^ [a-z]+ to [a-z]+\b"#, options: .regularExpression) != nil {
            return "too"
        }
        if word == "no", prefix.range(of: #"\b(?:to|anyone|anybody|you|they|we|i) $"#, options: [.caseInsensitive, .regularExpression]) != nil,
           suffix.range(of: #"^ (?:if|whether|why|how|when|where|what)\b"#, options: .regularExpression) != nil {
            return "know"
        }
        return nil
    }

    private func bestAlternative(for word: String, choices: [String], scores: [String: Double],
                                 group: [String], possessive: String?, prefix: String, suffix: String) -> String? {
        let lower = word.lowercased()
        guard let original = scores[word] else { return nil }
        var best: String?
        var margin = Self.highFrequencyFunctionWords.contains(lower) ? 5.0 : 2.1
        if lower == "whose" { margin = 6 }
        if lower == "or" { margin = 3.5 }
        if lower == "it's" || lower == "everyday" { margin = 1.75 }
        if lower == "its", suffix.range(of: #"^ (?:a|an|the) \p{L}"#, options: .regularExpression) != nil {
            margin = 0
        }
        for candidate in choices {
            guard let score = scores[candidate] else { continue }
            // Split words pay several log probabilities against one for their rival.
            let extraPieces = tokenizer.encodeCandidate(word).count - tokenizer.encodeCandidate(candidate).count
            let advantage = score - original - 2 * Double(max(0, extraPieces))
            guard advantage > margin, !Self.echoesContrast(candidate, in: prefix) else { continue }
            if Self.fixedMeaning.contains(lower), advantage < 12 { continue }
            if candidate != possessive, !group.contains(candidate), !group.contains(candidate.lowercased()) {
                let threshold = SpellingEngine.soundPair(lower, candidate) ? 4.8 : 8.0
                guard advantage >= threshold else { continue }
                if extraPieces > 0, score < -5, !SpellingEngine.soundPair(lower, candidate) { continue }
            }
            best = candidate
            margin = advantage
        }
        return best
    }

    private static func pluralAgreement(_ word: String, prefix: String, suffix: String) -> String? {
        if word == "does", SpellingEngine.isSentenceStart(prefix),
           suffix.range(of: #"^ (?:the|these|those|your|our|my) [a-z]+s [a-z]+\b"#, options: .regularExpression) != nil {
            return "do"
        }
        guard let plural = ["is": "are", "has": "have", "was": "were", "does": "do"][word],
              prefix.range(of: #"\b(?:both|many|several|these|those|two|three|four|five)(?: [a-z]+){0,4} [a-z]+s $"#,
                           options: [.caseInsensitive, .regularExpression]) != nil else { return nil }
        return plural
    }

    private static func echoesContrast(_ alternative: String, in prefix: String) -> Bool {
        guard alternative.count >= 5 else { return false }
        let recent = prefix.lowercased().split(whereSeparator: { !$0.isLetter }).suffix(7)
        guard recent.contains("not") || recent.contains("rather") || recent.contains("versus") else { return false }
        let stem = alternative.lowercased().dropLast(alternative.hasSuffix("s") ? 1 : 0)
        return recent.contains(stem) || recent.contains(Substring(stem + "s"))
    }

    // MARK: - Stage 3: Iterative GECToR Edit-Tagging

    private func applyGECToREdits(
        _ text: String,
        iterations: Int,
        minErrorProbability: Float,
        keepBias: Float,
        endsText: Bool,
        initialTags: [DecodedEdit]? = nil
    ) throws -> String {
        var words = RoBERTaTokenizer.tokenizeGECToRLine(text)
        guard !words.isEmpty else { return text }

        var didEdit = false
        for iteration in 0..<iterations {
            try Task.checkCancellation()
            let inputWords = ["$START"] + words
            let selectedTags: [DecodedEdit]
            if iteration == 0, let initialTags, initialTags.count == inputWords.count {
                selectedTags = initialTags
            } else {
                let encoded = tokenizer.encodeGECToRWords(inputWords, maxLength: Self.maxSequenceLength)
                guard encoded.wordStartIndices.count == inputWords.count else { break }

                selectedTags = try autoreleasepool {
                    let output = try runForwardPass(tokenIds: encoded.tokenIds)
                    return try decodeEditTags(
                        output: output,
                        words: inputWords,
                        wordStartIndices: encoded.wordStartIndices,
                        minErrorProbability: minErrorProbability,
                        keepBias: keepBias
                    )
                }
            }
            let nextWords = applyTags(selectedTags, to: inputWords, endsText: endsText)
            if nextWords == words { break }
            didEdit = true
            words = nextWords
            if words.isEmpty { break }
        }

        return didEdit ? RoBERTaTokenizer.detokenizeGECToRLine(words) : text
    }

    private func decodeEditTags(
        output: PassOutput,
        words: [String],
        wordStartIndices: [Int],
        minErrorProbability: Float,
        keepBias: Float
    ) throws -> [DecodedEdit] {
        let labelCount = output.labelLogits.shape[2].intValue
        var chosenTags: [DecodedEdit] = []
        chosenTags.reserveCapacity(wordStartIndices.count)

        let detectStrides = output.detectLogits.strides.map(\.intValue)
        let labelStrides = output.labelLogits.strides.map(\.intValue)
        let detectType = output.detectLogits.dataType
        let labelType = output.labelLogits.dataType
        guard (detectType == .float16 || detectType == .float32),
              (labelType == .float16 || labelType == .float32)
        else {
            throw RunnerError.predictionFailed("Unexpected CoreML output dataType")
        }

        output.detectLogits.withUnsafeBytes { detectRaw in
            output.labelLogits.withUnsafeBytes { labelRaw in
                let d16 = detectType == .float16 ? detectRaw.bindMemory(to: Float16.self) : nil
                let d32 = detectType == .float32 ? detectRaw.bindMemory(to: Float.self) : nil
                let l16 = labelType == .float16 ? labelRaw.bindMemory(to: Float16.self) : nil
                let l32 = labelType == .float32 ? labelRaw.bindMemory(to: Float.self) : nil

                @inline(__always) func readDetect(_ offset: Int) -> Float {
                    if let d16 { return Float(d16[offset]) }
                    return d32![offset]
                }
                @inline(__always) func readLabel(_ offset: Int) -> Float {
                    if let l16 { return Float(l16[offset]) }
                    return l32![offset]
                }

                for (word, tokenPos) in zip(words, wordStartIndices) {
                    // Detection probability of `$INCORRECT` (class 1)
                    let dBase = tokenPos * detectStrides[1]
                    let d0 = readDetect(dBase)
                    let d1 = readDetect(dBase + detectStrides[2])
                    let maxD = max(d0, d1)
                    let pIncorrect = exp(d1 - maxD) / (exp(d0 - maxD) + exp(d1 - maxD))
                    // A clear typo elsewhere in the line doesn't make this word wrong.
                    guard pIncorrect >= minErrorProbability else {
                        chosenTags.append(DecodedEdit(tag: "$KEEP", probability: 1.0))
                        continue
                    }

                    // Exact softmax over the edit logits matching GECToR (`probs[keep] += keepBias`)
                    let lBase = tokenPos * labelStrides[1]
                    let stride2 = labelStrides[2]
                    var maxLogit: Float = -Float.greatestFiniteMagnitude
                    for tagIdx in 0..<labelCount {
                        let value = readLabel(lBase + tagIdx * stride2)
                        if value > maxLogit { maxLogit = value }
                    }
                    var sumExp: Float = 0.0
                    var bestIdx = Self.keepLabelId
                    var bestExp: Float = -1.0
                    for tagIdx in 0..<labelCount {
                        if tagIdx == Self.oovLabelId { continue }
                        let e = exp(readLabel(lBase + tagIdx * stride2) - maxLogit)
                        sumExp += e
                        // The best edit is one that can be made: not the spelling tag, which the
                        // spelling stage has already decided, and not a verb form this verb doesn't have.
                        if tagIdx != Self.keepLabelId && e > bestExp && canApply(tagIdx, to: word) {
                            bestExp = e
                            bestIdx = tagIdx
                        }
                    }
                    let keepExp = exp(readLabel(lBase + Self.keepLabelId * stride2) - maxLogit)
                    let pKeep = (keepExp / max(sumExp, 1e-20)) + keepBias
                    let pBest = bestExp / max(sumExp, 1e-20)
                    if pKeep >= pBest || bestIdx == spellTagId {
                        bestIdx = Self.keepLabelId
                    }

                    let tag = bestIdx < editTags.count ? editTags[bestIdx] : "$KEEP"
                    let finalTag = (pBest < Self.strongEvidenceThreshold && Self.needsStrongEvidence(tag, for: word)) ? "$KEEP" : tag
                    chosenTags.append(DecodedEdit(tag: finalTag, probability: finalTag == "$KEEP" ? pKeep : pBest))
                }
            }
        }

        return chosenTags
    }

    private func canApply(_ tagIndex: Int, to word: String) -> Bool {
        guard tagIndex < editTags.count else { return false }
        let tag = editTags[tagIndex]
        guard tag.hasPrefix("$TRANSFORM_VERB_") else { return true }
        return inflectedVerb(word.lowercased(), code: String(tag.dropFirst("$TRANSFORM_VERB_".count))) != nil
    }

    private func inflectedVerb(_ lower: String, code: String) -> String? {
        if let listed = verbForms["\(lower)_\(code)"] { return listed }
        guard lower.count >= 3, lower.isAllLetters else { return nil }
        let derived: String
        switch code {
        case "VB_VBG":
            if lower.hasSuffix("ie") {
                derived = String(lower.dropLast(2)) + "ying"
            } else if lower.hasSuffix("e") && !lower.hasSuffix("ee") && !lower.hasSuffix("ye") && !lower.hasSuffix("oe") {
                derived = String(lower.dropLast()) + "ing"
            } else {
                derived = lower + "ing"
            }
        case "VB_VBD":
            if lower.hasSuffix("e") {
                derived = lower + "d"
            } else if lower.hasSuffix("y"), let beforeY = lower.dropLast().last, !"aeiou".contains(beforeY) {
                derived = String(lower.dropLast()) + "ied"
            } else {
                derived = lower + "ed"
            }
        default:
            return nil
        }
        return spellingEngine.isCommonWord(derived) ? derived : nil
    }

    // Don't rewrite tense or add a word just because part of a sentence
    // looks wrong. Keep ordinary punctuation and agreement fixes available.
    private static func needsStrongEvidence(_ tag: String, for word: String) -> Bool {
        if tag == "$DELETE" {
            return word == "," || articles.contains(word.lowercased())
                || ["of", "for", "by", "that", "with", "at"].contains(word.lowercased())
        }
        if tag.hasPrefix("$APPEND_") {
            // A possessive's apostrophe adds no word. The model writes "my sisters passport"
            // as "sister" and then "'s"; stopping the second step leaves "my sister passport".
            if tag == "$APPEND_'s" { return false }
            if tag == "$APPEND_," { return true }
            return !tag.dropFirst("$APPEND_".count).allSatisfy(\.isPunctuation)
        }
        if tag.hasPrefix("$REPLACE_") {
            let replacement = String(tag.dropFirst("$REPLACE_".count)).lowercased()
            if articles.contains(replacement) { return word == "the" || replacement == "the" }
            return ["in", "on", "at", "by", "from", "of", "for", "to", "with", "about", "into",
                    "it", "them"].contains(replacement)
        }
        return tag.hasPrefix("$TRANSFORM_VERB_") && tag != "$TRANSFORM_VERB_VB_VBZ" && tag != "$TRANSFORM_VERB_VBZ_VB"
    }

    private func isProtected(_ word: String, after previous: String) -> Bool {
        if word == "I" { return false }
        if word.contains(where: \.isNumber) || word.dropFirst().contains(where: \.isUppercase) { return true }
        let lower = word.lowercased()
        if SpellingEngine.mixedCaseBrands[lower] != nil || Self.fixedMeaning.contains(lower) { return true }
        if word.first?.isUppercase == true {
            let startsSentence = ["$START", ".", "!", "?"].contains(previous)
            if !startsSentence || spellingEngine.zipfFrequency(lower) < 4 { return true }
        }
        if word.contains(where: \.isLetter) && word.contains(where: { "@/._#<>`".contains($0) }) { return true }
        return word.count >= 3 && word.allSatisfy(\.isLetter) && spellingEngine.zipfFrequency(lower) == 0
    }

    private static let articles: Set<String> = ["a", "an", "the"]
    private static let present: Set<String> = ["am", "is", "are", "'m", "'s", "'re", "have", "has", "'ve", "do", "does"]
    private static let past: Set<String> = ["was", "were", "had", "did"]
    private static let auxiliaryTensePairs: Set<Set<String>> = [
        ["am", "was"], ["is", "was"], ["are", "were"], ["have", "had"], ["has", "had"], ["do", "did"], ["does", "did"],
    ]
    private static let modalTensePairs: Set<Set<String>> = [
        ["can", "could"], ["will", "would"], ["ca", "could"], ["wo", "would"],
    ]
    private static let stage3MinimumErrorProbability: Float = 0.30
    private static let strongEvidenceThreshold: Float = 0.50
    private static let tenseEditConfidenceThreshold: Float = 0.55
    private static let people: Set<String> = ["i", "you", "he", "she", "we", "they", "me", "him", "her", "us", "them"]
    private static let samePersonCasePairs: Set<Set<String>> = [
        ["i", "me"], ["he", "him"], ["she", "her"], ["we", "us"], ["they", "them"],
    ]
    private static let grammarWords: Set<String> = [
        "a", "an", "the", "be", "been", "being", "to", "of", "in", "on", "at", "for", "from",
        "with", "by", "about", "into", "as", "and", "but", "that", "than", "which", "who", "it",
        "this", "these", "those", "what", "there", "like", "rather", "'s", "'ve", "'re", "'m",
    ]

    private static let modalVerbs: Set<String> = ["can", "could", "may", "might", "must", "shall", "should", "will", "would"]

    private static let morphologicalEndings: Set<String> = [
        "", "s", "es", "ies", "ves", "fe", "f", "e", "ed", "d", "ing", "er", "est",
        "ly", "y", "al", "ic", "ive", "tion", "sion", "ation", "ment", "ness", "ity",
        "ful", "able", "ible", "n", "an", "ian", "ce", "cy", "t", "te", "ted",
        "ting", "ative", "ational", "or", "ler", "id", "ied",
    ]

    private static let shortStemEndings: Set<String> = [
        "", "s", "es", "e", "ed", "d", "ing", "y", "ied", "id",
    ]

    static func isMorphologicalPair(_ word: String, _ replacement: String) -> Bool {
        guard word.isAllLetters, replacement.isAllLetters,
              min(word.count, replacement.count) >= 3,
              !fixedMeaning.contains(word), !fixedMeaning.contains(replacement),
              !people.contains(word), !people.contains(replacement),
              !grammarWords.contains(word), !grammarWords.contains(replacement) else {
            return false
        }
        let shared = zip(word, replacement).prefix(while: { $0 == $1 }).count
        let wordTail = String(word.dropFirst(shared))
        let replacementTail = String(replacement.dropFirst(shared))
        let shorter = min(word.count, replacement.count)
        if shorter == 3 && shared == 2 {
            return max(word.count, replacement.count) >= 4
                && shortStemEndings.contains(wordTail) && shortStemEndings.contains(replacementTail)
        }
        let minimumPrefix = shorter <= 5 ? 3 : 4
        guard shared >= minimumPrefix else { return false }
        return morphologicalEndings.contains(wordTail) && morphologicalEndings.contains(replacementTail)
    }

    private static func allowsReplacement(of word: String, with replacement: String, probability: Float) -> Bool {
        if word == replacement { return true }
        if irregularPlurals[word] == replacement { return true }
        if word == "much" && replacement == "many" || word == "many" && replacement == "much" { return true }
        if (word == "it" && replacement == "them") || (word == "them" && replacement == "it") { return true }
        if fixedMeaning.contains(replacement) || replacement.contains(where: \.isNumber) { return false }
        if people.contains(word) && people.contains(replacement) {
            return samePersonCasePairs.contains([word, replacement])
        }
        if !fixedMeaning.contains(word), !people.contains(word), !people.contains(replacement),
           !grammarWords.contains(word), !grammarWords.contains(replacement),
           (pluralForm(of: word) == replacement || singularForm(of: word) == replacement) {
            return true
        }
        if word == "by" && ["in", "at"].contains(replacement) { return false }
        if word == "in" && replacement == "as" { return false }
        if word == "of" && replacement == "on" { return false }
        if auxiliaryTensePairs.contains([word, replacement]) { return probability >= tenseEditConfidenceThreshold }
        if present.contains(word) { return present.contains(replacement) }
        if past.contains(word) { return past.contains(replacement) }
        if SpellingEngine.confusableMap[word]?.contains(replacement) == true {
            return allowsConfusion(from: word, to: replacement)
        }
        if grammarWords.contains(word) && grammarWords.contains(replacement) { return true }
        if word == "they" && replacement == "that" { return true }
        if probability >= tenseEditConfidenceThreshold, isMorphologicalPair(word, replacement) { return true }
        return SpellingEngine.qwertyDamerauDistance(word, replacement) <= 1
    }

    private static let irregularPlurals = [
        "childs": "children", "mans": "men", "womans": "women", "foots": "feet",
        "tooths": "teeth", "mouses": "mice", "gooses": "geese", "sheeps": "sheep",
    ]

    private static let irregularSingularToPlural: [String: String] = [
        "life": "lives", "wife": "wives", "knife": "knives", "leaf": "leaves",
        "shelf": "shelves", "wolf": "wolves", "half": "halves", "self": "selves",
        "calf": "calves", "loaf": "loaves", "thief": "thieves",
        "child": "children", "man": "men", "woman": "women", "person": "people",
        "foot": "feet", "tooth": "teeth", "mouse": "mice", "goose": "geese", "ox": "oxen",
    ]
    private static let irregularPluralToSingular: [String: String] = Dictionary(
        uniqueKeysWithValues: irregularSingularToPlural.map { ($0.value, $0.key) }
    )

    /// Recheck each pass, including both sides of a merge. Punctuation can
    /// follow a protected word without giving the tagger permission to edit it.
    private func safeTag(_ edit: DecodedEdit, at index: Int, in words: [String], endsText: Bool) -> String {
        let tag = edit.tag
        if tag == "$KEEP" { return tag }
        let token = words[index]
        let lower = token.lowercased()
        let previous = index > 0 ? words[index - 1] : ""
        if Self.locationPrepositions.contains(lower), index + 2 < words.count,
           words[index + 1].first?.isUppercase == true, words[index + 2].first?.isUppercase == true {
            return "$KEEP"
        }
        if tag.hasPrefix("$MERGE_") || tag == "$APPEND_-" {
            guard index + 1 < words.count, !isProtected(words[index + 1], after: token),
                  !isProtected(token, after: previous) else { return "$KEEP" }
            if tag == "$MERGE_SPACE", !spellingEngine.isCommonWord(lower + words[index + 1].lowercased()) { return "$KEEP" }
            return tag
        }
        if tag.hasPrefix("$APPEND_") {
            let added = String(tag.dropFirst("$APPEND_".count)).lowercased()
            // How a text ends is for `finishingSentence`, which knows a fragment, a
            // heading, a list item and a link from a sentence. It only finishes
            // text that ends in a letter or a digit.
            if endsText, index == words.count - 1, [".", "!", "?"].contains(added),
               let last = token.last, last.isLetter || last.isNumber { return "$KEEP" }
            // Don't turn an already finite past-tense verb into a passive.
            if ["was", "were"].contains(added), index + 1 < words.count,
               verbForms["\(words[index + 1])_VBD_VB"] != nil { return "$KEEP" }
            if added == "'s" && ["its", "it’s", "it's", "'s"].contains(lower) { return "$KEEP" }
            if added.allSatisfy(\.isPunctuation) || Self.grammarWords.contains(added) { return tag }
            return Self.present.contains(added) || Self.past.contains(added) ? tag : "$KEEP"
        }
        if tag.hasPrefix("$TRANSFORM_CASE_CAPITAL"), token == lower {
            if Self.articles.contains(previous.lowercased()), spellingEngine.zipfFrequency(lower) == 0 { return "$KEEP" }
            return tag
        }
        // Allow high-confidence modal tense corrections (`can <-> could`, `will <-> would`,
        // and contracted `can't <-> couldn't`, `won't <-> wouldn't`) while preserving ALL-CAPS
        // words, mid-sentence proper names ("Will"), and valid contraction stems.
        if tag.hasPrefix("$REPLACE_") {
            let replacement = String(tag.dropFirst("$REPLACE_".count)).lowercased()
            if Self.modalTensePairs.contains([lower, replacement]) {
                let startsSentence = ["$START", ".", "!", "?"].contains(previous)
                let isProperOrAllCaps = token.dropFirst().contains(where: \.isUppercase)
                    || (token.first?.isUppercase == true && !startsSentence)
                guard !isProperOrAllCaps else { return "$KEEP" }
                let nextIsNegation = index + 1 < words.count && words[index + 1].lowercased() == "n't"
                if ["ca", "wo"].contains(lower) || ["ca", "wo"].contains(replacement) {
                    guard nextIsNegation else { return "$KEEP" }
                } else if nextIsNegation && ["can", "will"].contains(replacement) {
                    return "$KEEP"
                }
                return edit.probability >= Self.tenseEditConfidenceThreshold ? tag : "$KEEP"
            }
        }
        if isProtected(token, after: previous) { return "$KEEP" }
        if tag == "$DELETE" {
            if token == previous || !token.contains(where: \.isLetter) { return tag }
            if lower == "in", index + 1 < words.count, ["here", "there"].contains(words[index + 1]) { return "$KEEP" }
            if Self.articles.contains(lower), index + 1 < words.count,
               words[index + 1].first?.isNumber == true { return "$KEEP" }
            let removable = ["a", "an", "the", "be", "to", "of", "in", "on", "er", "for", "by", "that", "with", "at"]
            // Two competing participles after an auxiliary can be a spoken restart.
            if index + 1 < words.count, Self.past.contains(previous.lowercased()),
               verbForms["\(lower)_VBN_VB"] != nil, verbForms["\(words[index + 1])_VBN_VB"] != nil { return tag }
            return removable.contains(lower) ? tag : "$KEEP"
        }
        if lower == "it", index + 1 < words.count, words[index + 1] == "'s" { return "$KEEP" }
        if tag.hasPrefix("$REPLACE_") {
            let replacement = String(tag.dropFirst("$REPLACE_".count)).lowercased()
            if ["from", "to"].contains(lower), index + 1 < words.count,
               words[index + 1].first?.isUppercase == true { return "$KEEP" }
            if lower == "had", ["has", "have"].contains(replacement),
               index + 1 < words.count, words[index + 1].lowercased() == "been" {
                return "$KEEP"
            }
            return Self.allowsReplacement(of: lower, with: replacement, probability: edit.probability) ? tag : "$KEEP"
        }
        if tag.hasPrefix("$TRANSFORM_VERB_VB_"), Self.modalVerbs.contains(previous.lowercased()) {
            return "$KEEP"
        }
        if tag == "$TRANSFORM_VERB_VB_VBN" || tag == "$TRANSFORM_VERB_VB_VBD" {
            let subject = words[..<index].last { !["just", "usually", "always", "often"].contains($0.lowercased()) }
            if let subject, ["i", "you", "we", "they"].contains(subject.lowercased()) {
                if tag == "$TRANSFORM_VERB_VB_VBD", edit.probability >= Self.tenseEditConfidenceThreshold {
                    return tag
                }
                return "$KEEP"
            }
        }
        return tag
    }

    private func applyTags(_ edits: [DecodedEdit], to inputWords: [String], endsText: Bool) -> [String] {
        var result: [String] = []
        result.reserveCapacity(inputWords.count + 4)

        var index = 0
        // Whether the word before this one was itself replaced, removed or given another
        // verb form or number in this pass. A change of capitals doesn't count.
        var previousChanged = false
        while index < inputWords.count {
            let token = inputWords[index]
            var tag = safeTag(edits[index], at: index, in: inputWords, endsText: endsText)
            // The model writes "it's" as "its" in two edits: one on "it" and a deletion of "'s".
            // The deletion is applied with the edit to the word it attaches to, or not at all.
            if edits[index].tag == "$DELETE", Self.contractionPieces.contains(token.lowercased()) {
                tag = previousChanged ? "$DELETE" : "$KEEP"
            }
            previousChanged = tag == "$DELETE" || tag.hasPrefix("$REPLACE_")
                || tag.hasPrefix("$TRANSFORM_VERB_") || tag.hasPrefix("$TRANSFORM_AGREEMENT_")

            if index == 0 && token == "$START" {
                if tag.hasPrefix("$APPEND_") {
                    result.append(String(tag.dropFirst("$APPEND_".count)))
                }
                index += 1
                continue
            }

            if tag == "$KEEP" {
                result.append(token)
            } else if tag == "$DELETE" {
                // drop token
            } else if tag.hasPrefix("$REPLACE_") {
                result.append(String(tag.dropFirst("$REPLACE_".count)))
            } else if tag == "$APPEND_'" && token.hasSuffix("s") {
                // The tagger attaches a plural possessive even to a singular
                // name with a missing apostrophe. Don't emit a detached quote.
                if token.first?.isUppercase == true, let name = possessiveName(token.lowercased()) {
                    result.append(name)
                } else {
                    result.append(token + "'")
                }
            } else if tag == "$APPEND_-" {
                if index + 1 < inputWords.count {
                    result.append(token + "-" + inputWords[index + 1])
                    index += 2
                    continue
                } else {
                    result.append(token)
                    result.append("-")
                }
            } else if tag.hasPrefix("$APPEND_") {
                result.append(token)
                result.append(String(tag.dropFirst("$APPEND_".count)))
            } else if tag == "$MERGE_SPACE" {
                if index + 1 < inputWords.count {
                    result.append(token + inputWords[index + 1])
                    index += 2
                    continue
                } else {
                    result.append(token)
                }
            } else if tag == "$MERGE_HYPHEN" {
                if index + 1 < inputWords.count {
                    result.append(token + "-" + inputWords[index + 1])
                    index += 2
                    continue
                } else {
                    result.append(token)
                }
            } else if tag.hasPrefix("$TRANSFORM_") {
                result.append(contentsOf: applyTransformTag(tag, to: token))
            } else {
                result.append(token)
            }
            index += 1
        }
        return result
    }

    private func applyTransformTag(_ tag: String, to token: String) -> [String] {
        switch tag {
        case "$TRANSFORM_CASE_CAPITAL":
            return [token.prefix(1).uppercased() + token.dropFirst().lowercased()]
        case "$TRANSFORM_CASE_LOWER":
            return [token.lowercased()]
        case "$TRANSFORM_CASE_UPPER":
            return [token.uppercased()]
        case "$TRANSFORM_CASE_CAPITAL_1":
            return [token.prefix(1).uppercased() + token.dropFirst()]
        case "$TRANSFORM_SPLIT_HYPHEN":
            return token.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
        case "$TRANSFORM_AGREEMENT_PLURAL":
            return [Self.pluralForm(of: token)]
        case "$TRANSFORM_AGREEMENT_SINGULAR":
            return [Self.singularForm(of: token)]
        default:
            if tag.hasPrefix("$TRANSFORM_VERB_") {
                let verbCode = String(tag.dropFirst("$TRANSFORM_VERB_".count))
                if let inflected = inflectedVerb(token.lowercased(), code: verbCode) {
                    if token.first?.isUppercase == true {
                        return [inflected.prefix(1).uppercased() + inflected.dropFirst()]
                    }
                    return [inflected]
                }
            }
            return [token]
        }
    }

    static func pluralForm(of token: String) -> String {
        let lower = token.lowercased()
        if let irregular = irregularSingularToPlural[lower] {
            return token.first?.isUppercase == true ? irregular.prefix(1).uppercased() + irregular.dropFirst() : irregular
        }
        if lower.hasSuffix("y") && lower.count > 2,
           let beforeY = lower.dropLast().last, !"aeiou".contains(beforeY) {
            return String(token.dropLast()) + "ies"
        }
        if lower.hasSuffix("s") || lower.hasSuffix("x") || lower.hasSuffix("z")
            || lower.hasSuffix("ch") || lower.hasSuffix("sh") {
            return token + "es"
        }
        return token + "s"
    }

    static func singularForm(of token: String) -> String {
        let lower = token.lowercased()
        if let irregular = irregularPluralToSingular[lower] {
            return token.first?.isUppercase == true ? irregular.prefix(1).uppercased() + irregular.dropFirst() : irregular
        }
        if lower.hasSuffix("ies") && lower.count > 4 {
            return String(token.dropLast(3)) + "y"
        }
        if lower.hasSuffix("sses") || lower.hasSuffix("xes") || lower.hasSuffix("ches") || lower.hasSuffix("shes") {
            return String(token.dropLast(2))
        }
        if lower.hasSuffix("s") && !lower.hasSuffix("ss") && lower.count > 2 {
            return String(token.dropLast())
        }
        return token
    }

    // MARK: - CoreML Forward Pass & Exact Mmap'd MLM Log-Probability Math

    private func encodeMaskedWindow(
        prefix: String,
        suffix: String,
        maskCount: Int
    ) -> (tokenIds: [Int], firstMaskIndex: Int)? {
        let leadingSpace = !prefix.isEmpty && prefix.last == " "
        let trailingSpace = suffix.first == " "
        var leftSlice = Array(prefix.split(whereSeparator: \.isWhitespace).suffix(48))
        var rightSlice = Array(suffix.split(whereSeparator: \.isWhitespace).prefix(48))

        while true {
            let leftJoined = leftSlice.joined(separator: " ")
            let leftContext = (leadingSpace && !leftJoined.isEmpty) ? (leftJoined + " ") : leftJoined
            let rightJoined = rightSlice.joined(separator: " ")
            let rightContext = (trailingSpace && !rightJoined.isEmpty) ? (" " + rightJoined) : rightJoined

            let encoded = tokenizer.encodeWithMasks(before: leftContext, maskCount: maskCount, after: rightContext)
            if encoded.ids.count <= Self.maxSequenceLength {
                return (encoded.ids, encoded.firstMaskIndex)
            }
            if leftSlice.isEmpty && rightSlice.isEmpty {
                return nil
            }
            if leftSlice.count >= rightSlice.count && !leftSlice.isEmpty {
                leftSlice.removeFirst()
            } else if !rightSlice.isEmpty {
                rightSlice.removeLast()
            }
        }
    }

    private func scoreCandidatesInContext(
        prefix: String,
        suffix: String,
        candidates: [String],
        needsAbsoluteLogProb: Bool = true
    ) throws -> [String: Double] {
        var singleSubword: [(String, Int)] = []
        var multiSubword: [(String, [Int])] = []
        for candidate in candidates {
            let subtokens = tokenizer.encodeCandidate(candidate)
            if subtokens.count == 1 {
                singleSubword.append((candidate, subtokens[0]))
            } else if subtokens.count > 1 && subtokens.count <= 4 {
                multiSubword.append((candidate, subtokens))
            }
        }

        // Fast path: when all candidates are 1 subtoken and only relative margins matter
        // (90% of confusable checks), logZ cancels identically across candidates!
        let canUseRawLogits = !needsAbsoluteLogProb && multiSubword.isEmpty

        var scores: [String: Double] = [:]
        if !singleSubword.isEmpty,
           let (tokenIds, maskIdx) = encodeMaskedWindow(prefix: prefix, suffix: suffix, maskCount: 1)
        {
            let wordVector = try runForwardPassWordVector(tokenIds: tokenIds, at: maskIdx)
            if canUseRawLogits {
                let logits = rawCandidateLogits(mlmVector: wordVector, targetIds: singleSubword.map(\.1))
                for (candidate, tokenId) in singleSubword {
                    scores[candidate] = logits[tokenId]
                }
            } else {
                let logProbabilities = wordLogProbabilities(wordVector)
                for (candidate, tokenId) in singleSubword {
                    scores[candidate] = Double(logProbabilities[tokenId])
                }
            }
        }

        for (candidate, subtokens) in multiSubword {
            guard let (baseIds, firstMaskIdx) = encodeMaskedWindow(
                prefix: prefix, suffix: suffix, maskCount: subtokens.count
            ), firstMaskIdx + subtokens.count <= baseIds.count else {
                continue
            }

            // Chain-rule MLM scoring: P(t_0 | <mask>...) + P(t_1 | t_0, <mask>...) + ...
            var workingIds = baseIds
            var totalLogProb = 0.0
            for (offset, targetId) in subtokens.enumerated() {
                let wordVector = try runForwardPassWordVector(tokenIds: workingIds, at: firstMaskIdx + offset)
                totalLogProb += Double(wordLogProbabilities(wordVector)[targetId])
                workingIds[firstMaskIdx + offset] = targetId
            }
            scores[candidate] = totalLogProb
        }
        return scores
    }

    /// Computes raw MLM logits for just the few target token IDs (<0.01 ms).
    private func rawCandidateLogits(mlmVector: [Float], targetIds: [Int]) -> [Int: Double] {
        let hidden = hiddenSize
        var row = [Float](repeating: 0, count: hidden)
        var result: [Int: Double] = [:]
        wordEmbeddingsData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: Float16.self) else { return }
            for tokenId in targetIds where tokenId >= 0 && tokenId < Self.vocabularySize {
                let srcOffset = tokenId * hidden
                for i in 0..<hidden { row[i] = Float(base[srcOffset + i]) }
                var dot: Float = 0
                vDSP_dotpr(row, 1, mlmVector, 1, &dot, vDSP_Length(hidden))
                let bias = tokenId < mlmDecoderBias.count ? mlmDecoderBias[tokenId] : 0.0
                result[tokenId] = Double(dot + bias)
            }
        }
        return result
    }

    private func wordLogProbabilities(_ wordVector: [Float]) -> [Float] {
        wordLogProbabilities([wordVector])[0]
    }

    /// Computes exact `log_softmax` over all 50,265 RoBERTa vocabulary tokens for each word vector,
    /// using hardware-accelerated `vImageConvert_Planar16FtoPlanarF` + `vDSP_mmul` in 2,048-row tiles.
    /// Reading the word-embedding table is most of the cost, so several vectors share one reading of it.
    private func wordLogProbabilities(_ wordVectors: [[Float]]) -> [[Float]] {
        let vocabCount = mlmDecoderBias.count
        let hidden = hiddenSize
        let chunkRows = 2_048
        let count = wordVectors.count
        var tileBuffer = [Float](repeating: 0, count: chunkRows * hidden)
        var tileLogits = [Float](repeating: 0, count: chunkRows * count)
        // One column for each vector.
        var columns = [Float](repeating: 0, count: hidden * count)
        for (column, vector) in wordVectors.enumerated() {
            for row in 0..<hidden { columns[row * count + column] = vector[row] }
        }
        var logits = [[Float]](repeating: [Float](repeating: 0, count: vocabCount), count: count)

        wordEmbeddingsData.withUnsafeBytes { rawBuffer in
            guard let baseRaw = rawBuffer.baseAddress else { return }
            var rowStart = 0
            while rowStart < vocabCount {
                let rows = min(chunkRows, vocabCount - rowStart)
                let srcPtr = UnsafeMutableRawPointer(mutating: baseRaw.advanced(by: rowStart * hidden * MemoryLayout<Float16>.stride))
                tileBuffer.withUnsafeMutableBytes { dstBytes in
                    var srcV = vImage_Buffer(
                        data: srcPtr,
                        height: vImagePixelCount(rows),
                        width: vImagePixelCount(hidden),
                        rowBytes: hidden * MemoryLayout<Float16>.stride
                    )
                    var dstV = vImage_Buffer(
                        data: dstBytes.baseAddress!,
                        height: vImagePixelCount(rows),
                        width: vImagePixelCount(hidden),
                        rowBytes: hidden * MemoryLayout<Float>.stride
                    )
                    vImageConvert_Planar16FtoPlanarF(&srcV, &dstV, 0)
                }
                vDSP_mmul(
                    tileBuffer, 1,
                    columns, 1,
                    &tileLogits, 1,
                    vDSP_Length(rows), vDSP_Length(count), vDSP_Length(hidden)
                )
                for column in 0..<count {
                    for row in 0..<rows { logits[column][rowStart + row] = tileLogits[row * count + column] }
                }
                rowStart += rows
            }
        }

        for column in 0..<count {
            var maxLogit: Float = -Float.greatestFiniteMagnitude
            for index in 0..<vocabCount {
                logits[column][index] += mlmDecoderBias[index]
                maxLogit = max(maxLogit, logits[column][index])
            }
            var sumExp = 0.0
            for logit in logits[column] { sumExp += exp(Double(logit - maxLogit)) }
            let logZ = maxLogit + Float(log(sumExp))
            for index in 0..<vocabCount { logits[column][index] -= logZ }
        }
        return logits
    }

    /// Runs one CoreML pass inside an `autoreleasepool` and returns only the hidden-size
    /// word vector at one position, immediately freeing the `logits_labels` output tensor.
    private func runForwardPassWordVector(tokenIds: [Int], at position: Int) throws -> [Float] {
        try autoreleasepool {
            try Self.row(of: runForwardPass(tokenIds: tokenIds).wordVectors, at: min(position, Self.maxSequenceLength - 1))
        }
    }

    /// One position's values from a (1, L, N) model output.
    private static func row(of array: MLMultiArray, at position: Int) throws -> [Float] {
        let count = array.shape[2].intValue
        let strides = array.strides.map(\.intValue)
        var row = [Float](repeating: 0, count: count)
        switch array.dataType {
        case .float16:
            array.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Float16.self)
                for index in 0..<count { row[index] = Float(values[position * strides[1] + index * strides[2]]) }
            }
        case .float32:
            array.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Float.self)
                for index in 0..<count { row[index] = values[position * strides[1] + index * strides[2]] }
            }
        default:
            throw RunnerError.predictionFailed("Unexpected CoreML output dataType")
        }
        return row
    }

    private func runForwardPass(tokenIds: [Int]) throws -> PassOutput {
        forwardPassCount += 1
        let fixedLen = Self.maxSequenceLength
        let seqLen = min(tokenIds.count, fixedLen)
        let hidden = hiddenSize

        let embedsArray = try MLMultiArray(shape: [1, NSNumber(value: fixedLen), NSNumber(value: hidden)], dataType: .float16)
        let maskArray = try MLMultiArray(shape: [1, NSNumber(value: fixedLen)], dataType: .float16)

        embedsArray.withUnsafeMutableBytes { embedRaw, _ in
            maskArray.withUnsafeMutableBytes { maskRaw, _ in
                let embedDest = embedRaw.bindMemory(to: Float16.self)
                let maskDest = maskRaw.bindMemory(to: Float16.self)
                wordEmbeddingsData.withUnsafeBytes { rawWords in
                    guard let wordBase = rawWords.baseAddress?.assumingMemoryBound(to: Float16.self) else { return }
                    let padWordOffset = tokenizer.padTokenId * hidden
                    for pos in 0..<fixedLen {
                        let isReal = pos < seqLen
                        maskDest[pos] = isReal ? Float16(1.0) : Float16(0.0)
                        let tokenId = isReal ? min(max(tokenIds[pos], 0), Self.vocabularySize - 1) : tokenizer.padTokenId
                        let wordOffset = isReal ? (tokenId * hidden) : padWordOffset
                        let posId = isReal ? min(pos + Self.padPositionOffset, (positionEmbeddings.count / hidden) - 1) : 1
                        let posOffset = posId * hidden
                        let destOffset = pos * hidden

                        for d in 0..<hidden {
                            embedDest[destOffset + d] = wordBase[wordOffset + d] + positionEmbeddings[posOffset + d] + tokenTypeZero[d]
                        }
                    }
                }
            }
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "token_embeds": MLFeatureValue(multiArray: embedsArray),
            "attention_mask": MLFeatureValue(multiArray: maskArray),
        ])

        let prediction = try model.prediction(from: provider)
        guard let labelLogits = prediction.featureValue(for: "logits_labels")?.multiArrayValue,
              let detectLogits = prediction.featureValue(for: "logits_d")?.multiArrayValue,
              let wordVectors = prediction.featureValue(for: "mlm_vec")?.multiArrayValue
        else {
            throw RunnerError.predictionFailed("Missing expected output tensors")
        }
        return PassOutput(labelLogits: labelLogits, detectLogits: detectLogits, wordVectors: wordVectors)
    }

    private static func loadVerbForms(at url: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RunnerError.missingAsset("verb_forms.tsv")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        var map: [String: String] = [:]
        map.reserveCapacity(60_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "\t")
            guard parts.count == 2 else { continue }
            map[String(parts[0])] = String(parts[1])
        }
        return map
    }
}

// Only add missing punctuation after the model's pieces have been reassembled.
// Reuse its verb table rather than loading another language model in the keyboard.
extension EditTaggerRunner {
    private static let auxiliaries = present.union(past).union([
        "can", "could", "will", "would", "should", "shall", "may", "might", "must",
    ])
    private static let subjects: Set<String> = ["i", "we", "you", "he", "she", "they", "it"]
    private static let determiners: Set<String> = ["a", "an", "the", "my", "our", "your", "her", "his", "their", "its"]
    private static let demonstratives: Set<String> = ["this", "that", "these", "those", "there"]
    private static let questionWords: Set<String> = ["how", "what", "when", "where", "which", "who", "why", "whose"]

    func finishingSentence(in text: String) -> String {
        guard let last = text.last, last.isLetter || last.isNumber,
              text.first?.isLetter == true, !PolishLiterals.endsInLiteral(text),
              let sentence = Paragraphs.sentencesOf(text).last else { return text }
        let tokens = RoBERTaTokenizer.tokenizeGECToRLine(sentence)
        let words = tokens.map { $0.lowercased() }
        guard words.count >= 3, words[0].first?.isLetter == true, let end = words.last,
              !words.contains(":"), !words.contains("=") else { return text }
        guard !["and", "or", "the", "a", "an", "my", "your", "our", "because", "if", "to", "for", "with", "right"].contains(end),
              !end.contains("/"), !end.hasPrefix("#"), !end.hasPrefix("@") else { return text }
        // The tokenizer splits "can't we" into "ca", "n't", "we".
        if words.count >= 5, Self.subjects.contains(end), words[words.count - 2] == "n't" {
            let auxiliary = words[words.count - 3]
            if Self.auxiliaries.contains(auxiliary) || ["ca", "wo"].contains(auxiliary) { return text + "?" }
        }
        if let comma = words.lastIndex(of: ","), comma + 1 < words.count {
            let tail = words[(comma + 1)...]
            if tail.count == 1 && ["eh", "hey", "yeah", "no", "yes"].contains(end) { return text }
            if let start = tail.first, Self.questionWords.contains(start) || Self.auxiliaries.contains(start) {
                return text
            }
        }
        return text + sentenceEnding(words, tokens: tokens)
    }

    private func sentenceEnding(_ words: [String], tokens: [String]) -> String {
        let first = words[0]
        if Self.questionWords.contains(first) {
            // "How do we start" is a question. "How we start" may be a heading.
            if Self.auxiliaries.contains(words[1]) { return "?" }
            guard words.count >= 4, ["how", "which", "what", "whose"].contains(first),
                  !Self.subjects.contains(words[1]), !Self.determiners.contains(words[1]),
                  Self.auxiliaries.contains(words[2]) else { return "" }
            if first == "what" && verbForms["\(words[1])_VBD_VB"] != nil { return "." }
            return "?"
        }
        if Self.auxiliaries.contains(first) {
            let index = words[1] == "n't" ? 2 : 1
            guard index + 1 < words.count else { return "" }
            let subject = words[index]
            // With "Do it now" or "Have it ready", "it" is the object, not the subject.
            if ["do", "have"].contains(first) {
                if ["it", "this", "that"].contains(subject) { return "." }
                if Self.determiners.contains(subject) { return "" }
            }
            if Self.subjects.contains(subject) || Self.demonstratives.contains(subject) { return "?" }
            if Self.determiners.contains(subject) { return index + 2 < words.count ? "?" : "" }
            // Don't turn names like "Will Smith" or "May Chen" into questions.
            if tokens[index].first?.isUppercase == true && !["may", "will"].contains(first) { return "?" }
            return ""
        }
        return hasPredicate(words) ? "." : ""
    }

    private func hasPredicate(_ words: [String]) -> Bool {
        let first = words[0]
        if first == "please" { return verbForms["\(words[1])_VB_VBZ"] != nil || ["have", "do", "be"].contains(words[1]) }
        if Self.demonstratives.contains(first) && words[1] == "'s" { return true }
        if ["if", "unless", "while", "before", "after", "until", "because", "although"].contains(first) { return false }
        var position = Self.determiners.contains(first) ? 2 : 1
        while position < words.count && ["just", "really", "already", "still", "also", "never"].contains(words[position]) {
            position += 1
        }
        guard position < words.count else { return false }
        let verb = words[position]
        if Self.subjects.contains(first) {
            // The verb table covers inflections, not every verb (e.g. "I left").
            if ["'ll", "'d", "'m", "'re", "'ve", "'s"].contains(verb) { return position + 1 < words.count }
            return verb.first?.isLetter == true && !["and", "or", "to", "in", "on", "with", "for", "at"].contains(verb)
        }
        // Avoid treating a name or month (Will, May) as a verb anywhere in a heading.
        if words.dropFirst().dropLast().contains(where: { ["is", "are", "was", "were", "has", "had"].contains($0) }) {
            return true
        }
        if position + 1 < words.count && Self.auxiliaries.contains(verb) && verb != "'s" &&
            !["will", "may"].contains(verb) { return true }
        if verbForms["\(verb)_VBD_VB"] != nil { return true }
        // A final plural noun can look like a verb in headings such as "My weekend plans".
        return position + 1 < words.count && Self.determiners.contains(first) &&
            !["for", "of", "from"].contains(words[position + 1]) && verbForms["\(verb)_VBZ_VB"] != nil
    }
}
