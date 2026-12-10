import Accelerate
import CoreML
import Foundation

/// Runs SimplePolish's unified CoreML RoBERTa-base blended cleanup engine on
/// Apple's Neural Engine (`MLComputeUnits.cpuAndNeuralEngine`).
///
/// Memory design:
/// - The 50,266 × 768 FP16 word embedding table (73.6 MB) is memory-mapped
///   read-only (`mmap`) rather than embedded in the CoreML model, adding only
///   ~0.1 MB of dirty RAM and serving both input embedding lookup and MLM
///   candidate scoring.
/// - Only the 12 Transformer layers + GECToR edit head + MLM dense/LayerNorm
///   run inside CoreML (INT8 weights, ~86 MB on disk, ~23 MB runtime RAM,
///   ~2.4 ms per forward pass on Apple Neural Engine).
final class EditTaggerRunner: @unchecked Sendable {
    static let hiddenSize = 768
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
        let labelLogits: MLMultiArray   // (1, L, 5001)
        let detectLogits: MLMultiArray  // (1, L, 2)
        let mlmVector: [Float]          // (768,)
    }

    private let model: MLModel
    let tokenizer: RoBERTaTokenizer
    let spellingEngine: SpellingEngine
    private let wordEmbeddingsData: Data         // mmap'd 50266 * 768 * 2 bytes (FP16)
    private let positionEmbeddings: [Float16]    // 514 * 768
    private let tokenTypeZero: [Float16]         // 768
    private let mlmDecoderBias: [Float]          // 50265
    private let editTags: [String]               // 5002 tags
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

        let wordEmbedURL = bundleDirectory.appendingPathComponent("word_embeddings.fp16")
        let mappedWords = try Data(contentsOf: wordEmbedURL, options: .mappedIfSafe)
        let expectedWordBytes = Self.vocabularySize * Self.hiddenSize * MemoryLayout<Float16>.stride
        guard mappedWords.count == expectedWordBytes else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.wordEmbeddingsData = mappedWords

        let posData = try Data(contentsOf: bundleDirectory.appendingPathComponent("position_embeddings.fp16"))
        let rowBytesFP16 = Self.hiddenSize * MemoryLayout<Float16>.stride
        guard posData.count >= 2 * rowBytesFP16 && posData.count % rowBytesFP16 == 0 else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.positionEmbeddings = posData.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }

        let typeData = try Data(contentsOf: bundleDirectory.appendingPathComponent("token_type_zero.fp16"))
        guard typeData.count == rowBytesFP16 else {
            throw RunnerError.invalidEmbeddingTable
        }
        self.tokenTypeZero = typeData.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }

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
    /// 1) Layer 1 + MLM Noisy-Channel spelling correction
    /// 2) MLM Noisy-Channel real-word confusable / QWERTY-slip resolution
    /// 3) Iterative GECToR edit-tagging (grammar, tense, punctuation, fillers)
    /// 4) Mixed-case tech brands & light punctuation spacing polish
    func cleanLine(
        _ line: String,
        spellingCandidates: [(word: String, candidates: [String], appleCandidates: Set<String>)]
    ) throws -> String {
        let trimmed = Self.normalizeSmartPunctuation(line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var working = SpellingEngine.restoreMissingApostrophes(in: trimmed)
        working = try applyNoisyChannelSpelling(working, candidates: spellingCandidates)
        working = try applyConfusableResolution(working)
        working = try applyGECToREdits(working, iterations: 4, minErrorProbability: 0.45, keepBias: 0.10)
        working = SpellingEngine.postPolish(working)
        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Stage 1: Noisy-Channel Spelling (Phonetic + QWERTY + Bidirectional MLM)

    private func applyNoisyChannelSpelling(
        _ text: String,
        candidates: [(word: String, candidates: [String], appleCandidates: Set<String>)]
    ) throws -> String {
        var current = text
        for item in candidates {
            try Task.checkCancellation()
            let originalLower = item.word.lowercased()
            if SpellingEngine.uppercasedTechAcronyms.contains(originalLower)
                || SpellingEngine.mixedCaseBrands[originalLower] != nil
            {
                continue
            }
            let escaped = NSRegularExpression.escapedPattern(for: item.word)
            guard let regex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b") else { continue }

            var searchStart = 0
            while searchStart < (current as NSString).length {
                try Task.checkCancellation()
                let nsCurrent = current as NSString
                let searchRange = NSRange(location: searchStart, length: nsCurrent.length - searchStart)
                guard let match = regex.firstMatch(in: current, range: searchRange) else { break }
                if SpellingEngine.isEmbeddedIdentifier(range: match.range, in: nsCurrent, excludeApostrophes: true) {
                    searchStart = match.range.location + match.range.length
                    continue
                }

                let prefix = nsCurrent.substring(to: match.range.location)
                let suffix = nsCurrent.substring(from: match.range.location + match.range.length)
                let prevWord = prefix
                    .split(whereSeparator: \.isWhitespace).last
                    .map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""

                let logProbs = try scoreCandidatesInContext(prefix: prefix, suffix: suffix, candidates: item.candidates)
                guard !logProbs.isEmpty else {
                    searchStart = match.range.location + match.range.length
                    continue
                }

                let originalPhonetic = SpellingEngine.phoneticKey(originalLower)
                var bestCandidate = item.word
                var bestScore = -Double.greatestFiniteMagnitude

                for candidate in item.candidates {
                    guard let lmScore = logProbs[candidate] else { continue }
                    let candidateLower = candidate.lowercased()
                    let editDistance = SpellingEngine.qwertyDamerauDistance(originalLower, candidateLower, maxCost: 5.0)
                    let candPhonetic = SpellingEngine.phoneticKey(candidateLower)
                    let phoneticBonus = (!originalPhonetic.isEmpty && originalPhonetic == candPhonetic) ? 2.6 : 0.0
                    let appleBonus = item.appleCandidates.contains(candidateLower) ? 0.8 : 0.0
                    let firstBonus = candidateLower.first == originalLower.first ? 0.9 : 0.0
                    let repeatPenalty: Double = (
                        prevWord.count >= 5 && candidateLower.count >= 5
                        && prevWord.prefix(5) == candidateLower.prefix(5)
                    ) ? -5.5 : 0.0

                    let totalScore = lmScore - 3.8 * editDistance + phoneticBonus + appleBonus + firstBonus + repeatPenalty
                    if totalScore > bestScore {
                        bestScore = totalScore
                        bestCandidate = candidate
                    }
                }

                if spellingEngine.zipfFrequency(originalLower) >= 1.85, (logProbs[bestCandidate] ?? -20.0) < -7.5 {
                    bestCandidate = item.word
                }
                if bestCandidate != item.word {
                    if item.word.first?.isUppercase == true && bestCandidate.first?.isLowercase == true {
                        bestCandidate = bestCandidate.prefix(1).uppercased() + bestCandidate.dropFirst()
                    }
                    current = prefix + bestCandidate + suffix
                    searchStart = (prefix as NSString).length + (bestCandidate as NSString).length
                } else {
                    searchStart = match.range.location + match.range.length
                }
            }
        }
        return current
    }

    // MARK: - Stage 2: Noisy-Channel Real-Word Confusable Resolution

    private static let highFrequencyFunctionWords: Set<String> = [
        "of", "or", "off", "for", "an", "and", "in", "on", "it", "is", "if",
        "the", "they", "them", "then", "that", "to", "too", "two", "no", "know",
        "was", "were", "where", "what", "when", "with", "be", "by", "at", "as",
    ]

    private func applyConfusableResolution(_ text: String) throws -> String {
        guard let wordRegex = try? NSRegularExpression(pattern: "\\b[A-Za-z]+(?:'[A-Za-z]+)?\\b") else {
            return text
        }
        var current = text
        var checkedOffsets = Set<Int>()
        var replacementsMade = 0

        while replacementsMade < 8 {
            try Task.checkCancellation()
            let nsCurrent = current as NSString
            let matches = wordRegex.matches(in: current, range: NSRange(location: 0, length: nsCurrent.length))
            var changedThisPass = false

            for match in matches {
                try Task.checkCancellation()
                if checkedOffsets.contains(match.range.location) { continue }
                if SpellingEngine.isEmbeddedIdentifier(range: match.range, in: nsCurrent) { continue }
                let word = nsCurrent.substring(with: match.range)
                if (word == word.uppercased() && word.count >= 2) || word.dropFirst().contains(where: \.isUppercase) {
                    continue
                }
                let lower = word.lowercased()
                guard let alternatives = SpellingEngine.confusableMap[lower], !alternatives.isEmpty else {
                    continue
                }
                checkedOffsets.insert(match.range.location)

                let prefix = nsCurrent.substring(to: match.range.location)
                let suffix = nsCurrent.substring(from: match.range.location + match.range.length)
                let isTitleCase = word.first?.isUppercase == true && word.dropFirst().allSatisfy { !$0.isUppercase }
                let displayAlts = alternatives.map { alt in
                    isTitleCase ? (alt.prefix(1).uppercased() + alt.dropFirst()) : alt
                }

                let logProbs = try scoreCandidatesInContext(
                    prefix: prefix, suffix: suffix, candidates: [word] + displayAlts, needsAbsoluteLogProb: false
                )
                guard let originalLM = logProbs[word] else { continue }

                let requiredMargin: Double = Self.highFrequencyFunctionWords.contains(lower) ? 3.5 : 2.1
                var bestReplacement: String?
                var bestMargin = requiredMargin

                for alt in displayAlts {
                    guard let altLM = logProbs[alt] else { continue }
                    let margin = altLM - originalLM
                    if margin > bestMargin {
                        bestMargin = margin
                        bestReplacement = alt
                    }
                }

                if let replacement = bestReplacement {
                    current = prefix + replacement + suffix
                    replacementsMade += 1
                    changedThisPass = true
                    break
                }
            }
            if !changedThisPass { break }
        }
        return current
    }

    // MARK: - Stage 3: Iterative GECToR Edit-Tagging

    private func applyGECToREdits(
        _ text: String,
        iterations: Int,
        minErrorProbability: Float,
        keepBias: Float
    ) throws -> String {
        var words = RoBERTaTokenizer.tokenizeGECToRLine(text)
        guard !words.isEmpty else { return text }

        var didEdit = false
        for _ in 0..<iterations {
            try Task.checkCancellation()
            let inputWords = ["$START"] + words
            let encoded = tokenizer.encodeGECToRWords(inputWords, maxLength: Self.maxSequenceLength)
            guard encoded.wordStartIndices.count == inputWords.count else { break }

            let (shouldEdit, selectedTags): (Bool, [String]) = try autoreleasepool {
                let output = try runForwardPass(tokenIds: encoded.tokenIds, maskIndex: 0)
                return try decodeEditTags(
                    output: output,
                    wordStartIndices: encoded.wordStartIndices,
                    minErrorProbability: minErrorProbability,
                    keepBias: keepBias
                )
            }
            if !shouldEdit { break }

            let nextWords = applyTags(selectedTags, to: inputWords)
            if nextWords == words { break }
            didEdit = true
            words = nextWords
            if words.isEmpty { break }
        }

        return didEdit ? RoBERTaTokenizer.detokenizeGECToRLine(words) : text
    }

    private func decodeEditTags(
        output: PassOutput,
        wordStartIndices: [Int],
        minErrorProbability: Float,
        keepBias: Float
    ) throws -> (shouldEdit: Bool, tags: [String]) {
        let labelCount = output.labelLogits.shape[2].intValue
        var maxErrorProbability: Float = 0.0
        var chosenTags: [String] = []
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

        var anyChange = false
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

                for tokenPos in wordStartIndices {
                    // Detection probability of `$INCORRECT` (class 1)
                    let dBase = tokenPos * detectStrides[1]
                    let d0 = readDetect(dBase)
                    let d1 = readDetect(dBase + detectStrides[2])
                    let maxD = max(d0, d1)
                    let pIncorrect = exp(d1 - maxD) / (exp(d0 - maxD) + exp(d1 - maxD))
                    if pIncorrect > maxErrorProbability { maxErrorProbability = pIncorrect }

                    // Exact softmax over the 5,001 edit logits matching GECToR (`probs[keep] += keepBias`)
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
                        if tagIdx != Self.keepLabelId && e > bestExp {
                            bestExp = e
                            bestIdx = tagIdx
                        }
                    }
                    let keepExp = exp(readLabel(lBase + Self.keepLabelId * stride2) - maxLogit)
                    let pKeep = (keepExp / max(sumExp, 1e-20)) + keepBias
                    let pBest = bestExp / max(sumExp, 1e-20)
                    if pKeep >= pBest {
                        bestIdx = Self.keepLabelId
                    }

                    let tag = bestIdx < editTags.count ? editTags[bestIdx] : "$KEEP"
                    if tag != "$KEEP" { anyChange = true }
                    chosenTags.append(tag)
                }
            }
        }

        let shouldEdit = anyChange && maxErrorProbability >= minErrorProbability
        return (shouldEdit, chosenTags)
    }

    private func applyTags(_ tags: [String], to inputWords: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(inputWords.count + 4)

        var index = 0
        while index < inputWords.count {
            let token = inputWords[index]
            let tag = index < tags.count ? tags[index] : "$KEEP"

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
            return [inflectPlural(token)]
        case "$TRANSFORM_AGREEMENT_SINGULAR":
            return [inflectSingular(token)]
        default:
            if tag.hasPrefix("$TRANSFORM_VERB_") {
                let verbCode = String(tag.dropFirst("$TRANSFORM_VERB_".count))
                let key = "\(token.lowercased())_\(verbCode)"
                if let inflected = verbForms[key] {
                    if token.first?.isUppercase == true {
                        return [inflected.prefix(1).uppercased() + inflected.dropFirst()]
                    }
                    return [inflected]
                }
            }
            return [token]
        }
    }

    private func inflectPlural(_ token: String) -> String {
        let lower = token.lowercased()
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

    private func inflectSingular(_ token: String) -> String {
        let lower = token.lowercased()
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

    /// Computes exact RoBERTa MLM log-probabilities for every candidate (supporting both
    /// 1-subtoken and multi-subtoken words like `lessor` or `savor`) using the mmap'd
    /// FP16 word embeddings (`0 MB` extra dirty RAM) and exact `logSumExp` normalization.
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
            let mlmVector = try runForwardPassMLMOnly(tokenIds: tokenIds, maskIndex: maskIdx)
            let targetIds = singleSubword.map(\.1)
            let logProbs = canUseRawLogits
                ? rawCandidateLogits(mlmVector: mlmVector, targetIds: targetIds)
                : exactLogSoftmax(mlmVector: mlmVector, targetIds: targetIds)
            for (candidate, tokenId) in singleSubword {
                if let lp = logProbs[tokenId] {
                    scores[candidate] = lp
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
                let mlmVector = try runForwardPassMLMOnly(tokenIds: workingIds, maskIndex: firstMaskIdx + offset)
                let lp = exactLogSoftmax(mlmVector: mlmVector, targetIds: [targetId])[targetId] ?? -25.0
                totalLogProb += lp
                workingIds[firstMaskIdx + offset] = targetId
            }
            scores[candidate] = totalLogProb
        }
        return scores
    }

    /// Computes raw MLM logits for just the few target token IDs (<0.01 ms).
    private func rawCandidateLogits(mlmVector: [Float], targetIds: [Int]) -> [Int: Double] {
        let hidden = Self.hiddenSize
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

    /// Computes exact `log_softmax` over all 50,265 RoBERTa vocabulary tokens using hardware-accelerated
    /// `vImageConvert_Planar16FtoPlanarF` + `vDSP_mmul` in 2,048-row tiles (0 persistent RAM, ~2 ms).
    private func exactLogSoftmax(mlmVector: [Float], targetIds: [Int]) -> [Int: Double] {
        let vocabCount = 50_265
        let hidden = Self.hiddenSize
        let chunkRows = 2_048
        var tileBuffer = [Float](repeating: 0, count: chunkRows * hidden)
        var chunkLogits = [Float](repeating: 0, count: chunkRows)
        var targetLogits: [Int: Float] = [:]
        let targetSet = Set(targetIds)

        var maxLogit: Float = -Float.greatestFiniteMagnitude
        var sumExp: Double = 0.0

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
                    mlmVector, 1,
                    &chunkLogits, 1,
                    vDSP_Length(rows), 1, vDSP_Length(hidden)
                )

                for i in 0..<rows {
                    let tokenId = rowStart + i
                    let bias = tokenId < mlmDecoderBias.count ? mlmDecoderBias[tokenId] : 0.0
                    let logit = chunkLogits[i] + bias
                    if targetSet.contains(tokenId) {
                        targetLogits[tokenId] = logit
                    }
                    if logit > maxLogit {
                        if sumExp > 0 {
                            sumExp *= exp(Double(maxLogit - logit))
                        }
                        maxLogit = logit
                    }
                    sumExp += exp(Double(logit - maxLogit))
                }
                rowStart += rows
            }
        }

        let logZ = Double(maxLogit) + log(max(sumExp, 1e-30))
        var result: [Int: Double] = [:]
        for tokenId in targetIds {
            if let logit = targetLogits[tokenId] {
                result[tokenId] = Double(logit) - logZ
            }
        }
        return result
    }

    /// Runs one CoreML pass inside an `autoreleasepool` and returns only the 768-element
    /// `mlmVector`, immediately freeing the 1.28 MB `logits_labels` output tensor.
    private func runForwardPassMLMOnly(tokenIds: [Int], maskIndex: Int) throws -> [Float] {
        try autoreleasepool {
            try runForwardPass(tokenIds: tokenIds, maskIndex: maskIndex).mlmVector
        }
    }

    private func runForwardPass(tokenIds: [Int], maskIndex: Int) throws -> PassOutput {
        let fixedLen = Self.maxSequenceLength
        let seqLen = min(tokenIds.count, fixedLen)
        let hidden = Self.hiddenSize

        let embedsArray = try MLMultiArray(shape: [1, NSNumber(value: fixedLen), NSNumber(value: hidden)], dataType: .float16)
        let maskArray = try MLMultiArray(shape: [1, NSNumber(value: fixedLen)], dataType: .float16)
        let maskIndexArray = try MLMultiArray(shape: [1], dataType: .int32)
        maskIndexArray[0] = NSNumber(value: Int32(min(maskIndex, fixedLen - 1)))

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
            "mask_index": MLFeatureValue(multiArray: maskIndexArray),
        ])

        let prediction = try model.prediction(from: provider)
        guard let labelLogits = prediction.featureValue(for: "logits_labels")?.multiArrayValue,
              let detectLogits = prediction.featureValue(for: "logits_d")?.multiArrayValue,
              let mlmArray = prediction.featureValue(for: "mlm_vec")?.multiArrayValue
        else {
            throw RunnerError.predictionFailed("Missing expected output tensors")
        }

        var mlmVec = [Float](repeating: 0, count: hidden)
        switch mlmArray.dataType {
        case .float16:
            mlmArray.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Float16.self)
                for i in 0..<hidden { mlmVec[i] = Float(ptr[i]) }
            }
        case .float32:
            mlmArray.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Float.self)
                for i in 0..<hidden { mlmVec[i] = ptr[i] }
            }
        default:
            throw RunnerError.predictionFailed("Unexpected mlm_vec dataType")
        }

        return PassOutput(labelLogits: labelLogits, detectLogits: detectLogits, mlmVector: mlmVec)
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
