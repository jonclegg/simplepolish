import Foundation

/// Pure-Swift byte-level BPE tokenizer matching HuggingFace `gotutiyan/gector-roberta-base-5k`
/// (`add_prefix_space = true`, `$START = 50265`, `<mask> = 50264`), plus dot-preserving PTB
/// word tokenization and detokenization for GECToR.
final class RoBERTaTokenizer: @unchecked Sendable {
    let bosTokenId: Int = 0
    let padTokenId: Int = 1
    let eosTokenId: Int = 2
    let unkTokenId: Int = 3
    let maskTokenId: Int = 50264
    let startTokenId: Int

    private let encoder: [String: Int]
    private let wholeWords: [Int: String]
    private let bpeRanks: [String: Int]
    private let byteEncoder: [UInt8: Character]
    private let splitRegex: NSRegularExpression
    private var cache: [String: [Int]] = [:]
    private let cacheLock = NSLock()

    init(vocabURL: URL, mergesURL: URL) throws {
        let vocabData = try Data(contentsOf: vocabURL)
        guard let decoded = try JSONSerialization.jsonObject(with: vocabData) as? [String: Int] else {
            throw NSError(domain: "RoBERTaTokenizer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid vocab.json"])
        }
        self.encoder = decoded
        self.byteEncoder = Self.buildByteEncoder()
        // RoBERTa's byte encoding marks a space with Ġ. Only decode entire
        // words made of letters, never a suffix, a number or punctuation.
        let byteDecoder = Dictionary(uniqueKeysWithValues: byteEncoder.map { ($1, $0) })
        var words: [Int: String] = [:]
        for (piece, identifier) in decoded where piece.first == "Ġ" {
            let bytes = piece.dropFirst().compactMap { byteDecoder[$0] }
            guard bytes.count == piece.count - 1, let word = String(bytes: bytes, encoding: .utf8),
                  !word.isEmpty, word.unicodeScalars.allSatisfy({ Self.letters.contains($0.properties.generalCategory) })
            else { continue }
            words[identifier] = word
        }
        wholeWords = words
        self.startTokenId = decoded["$START"] ?? 50265

        let mergesText = try String(contentsOf: mergesURL, encoding: .utf8)
        var ranks: [String: Int] = [:]
        var rank = 0
        for line in mergesText.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#version") { continue }
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            ranks["\(parts[0]) \(parts[1])"] = rank
            rank += 1
        }
        self.bpeRanks = ranks
        self.splitRegex = try NSRegularExpression(
            pattern: "'s|'t|'re|'ve|'m|'ll|'d| ?\\p{L}+| ?\\p{N}+| ?[^\\s\\p{L}\\p{N}]+|\\s+(?!\\S)|\\s+"
        )
    }

    /// Encodes `before` + `maskCount` consecutive `<mask>` tokens + `after` into RoBERTa token IDs
    /// matching HuggingFace `add_prefix_space=True` (no stray standalone space token before `<mask>`).
    func encodeWithMasks(before: String, maskCount: Int, after: String) -> (ids: [Int], firstMaskIndex: Int) {
        var ids: [Int] = [bosTokenId]
        let trimmedBefore = before.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if !trimmedBefore.isEmpty {
            let prefixedBefore = trimmedBefore.hasPrefix(" ") ? trimmedBefore : (" " + trimmedBefore)
            appendEncodedText(prefixedBefore, into: &ids)
        }
        let firstMaskIndex = ids.count
        for _ in 0..<maskCount {
            ids.append(maskTokenId)
        }
        if !after.isEmpty {
            appendEncodedText(after, into: &ids)
        }
        ids.append(eosTokenId)
        return (ids, firstMaskIndex)
    }

    /// Encodes a GECToR word sequence (`["$START", w1, w2, ...]`) matching HuggingFace
    /// `tok(words, is_split_into_words=True)` with `add_prefix_space=True`.
    func encodeGECToRWords(_ words: [String], maxLength: Int = 128) -> (tokenIds: [Int], wordStartIndices: [Int]) {
        var tokenIds: [Int] = [bosTokenId]
        var wordStarts: [Int] = []

        for (index, word) in words.enumerated() {
            let subtokens: [Int]
            if index == 0 && word == "$START" {
                subtokens = [startTokenId]
            } else {
                subtokens = encodeWordPiece(" " + word)
            }
            if tokenIds.count + subtokens.count + 1 > maxLength { break }
            wordStarts.append(tokenIds.count)
            tokenIds.append(contentsOf: subtokens)
        }
        tokenIds.append(eosTokenId)
        return (tokenIds, wordStarts)
    }

    /// Encodes a candidate word with a leading space (`add_prefix_space=True`).
    func encodeCandidate(_ candidate: String) -> [Int] {
        encodeWordPiece(" " + candidate)
    }

    /// What Python's `str.isalpha` counts as a letter.
    private static let letters: Set<Unicode.GeneralCategory> = [
        .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
    ]

    /// The word a vocabulary piece spells when it is a whole word after a space.
    func wholeWord(for identifier: Int) -> String? { wholeWords[identifier] }

    private func encodeWordPiece(_ text: String) -> [Int] {
        var ids: [Int] = []
        appendEncodedText(text, into: &ids)
        return ids
    }

    private func appendEncodedText(_ text: String, into ids: inout [Int]) {
        let nsText = text as NSString
        let matches = splitRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            let chunk = nsText.substring(with: match.range)
            ids.append(contentsOf: encodeRawChunk(chunk))
        }
    }

    private func encodeRawChunk(_ chunk: String) -> [Int] {
        guard !chunk.isEmpty else { return [] }
        cacheLock.lock()
        if let cached = cache[chunk] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        var encodedChars = ""
        for byte in chunk.utf8 {
            if let ch = byteEncoder[byte] {
                encodedChars.append(ch)
            }
        }
        let pieces = bpe(encodedChars)
        let ids = pieces.map { encoder[$0] ?? unkTokenId }

        cacheLock.lock()
        if cache.count > 16_384 { cache.removeAll(keepingCapacity: true) }
        cache[chunk] = ids
        cacheLock.unlock()
        return ids
    }

    private func bpe(_ token: String) -> [String] {
        var word = token.map { String($0) }
        if word.count <= 1 { return word }

        while word.count > 1 {
            var bestRank = Int.max
            var bestPair: (String, String)?
            for index in 0..<(word.count - 1) {
                let key = "\(word[index]) \(word[index + 1])"
                if let rank = bpeRanks[key], rank < bestRank {
                    bestRank = rank
                    bestPair = (word[index], word[index + 1])
                }
            }
            guard let (first, second) = bestPair else { break }

            var merged: [String] = []
            merged.reserveCapacity(word.count)
            var index = 0
            while index < word.count {
                if index + 1 < word.count && word[index] == first && word[index + 1] == second {
                    merged.append(first + second)
                    index += 2
                } else {
                    merged.append(word[index])
                    index += 1
                }
            }
            word = merged
        }
        return word
    }

    private static func buildByteEncoder() -> [UInt8: Character] {
        var bs: [Int] = []
        bs.append(contentsOf: Int(Character("!").asciiValue!)...Int(Character("~").asciiValue!))
        bs.append(contentsOf: 0xA1...0xAC)
        bs.append(contentsOf: 0xAE...0xFF)
        var cs = bs
        var extra = 0
        for byte in 0..<256 where !bs.contains(byte) {
            bs.append(byte)
            cs.append(256 + extra)
            extra += 1
        }
        var map: [UInt8: Character] = [:]
        for (byte, scalarValue) in zip(bs, cs) {
            if let scalar = UnicodeScalar(scalarValue) {
                map[UInt8(byte)] = Character(scalar)
            }
        }
        return map
    }

    // MARK: - Dot-Preserving PTB Word Tokenization & Detokenization (for GECToR)

    private static let internalDotRegex = try! NSRegularExpression(pattern: "(?<=[A-Za-z0-9])\\.(?=[A-Za-z0-9])")
    private static let internalColonRegex = try! NSRegularExpression(pattern: "(?<=[A-Za-z]):(?=//)|(?<=\\d):(?=\\d)")
    private static let ntSplitRegex = try! NSRegularExpression(pattern: "([A-Za-z])(n't)\\b", options: .caseInsensitive)
    private static let suffixSplitRegex = try! NSRegularExpression(pattern: "([A-Za-z])('(?:s|m|re|ve|ll|d))\\b", options: .caseInsensitive)
    private static let outerPunctRegex = try! NSRegularExpression(pattern: "([.,!?;:\"()\\[\\]])")

    /// Splits a paragraph line into GECToR tokens matching `tokenize_line_ptb` in Python:
    /// preserves `%`, `<`, `>`, `/`, `100x`, `140ms`, `M5`, `v1`, `5-10`, URLs (`https://...`),
    /// clock times (`10:30`), and dotted names (`llama.cpp`, `v1.2`), while splitting standard
    /// English contractions (`don't` -> `do`, `n't`).
    static func tokenizeGECToRLine(_ text: String) -> [String] {
        var s = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")

        s = internalDotRegex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "\u{0001}")
        s = internalColonRegex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "\u{0002}")
        s = ntSplitRegex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "$1 $2")
        s = suffixSplitRegex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "$1 $2")
        s = outerPunctRegex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " $1 ")

        return s
            .split(whereSeparator: \.isWhitespace)
            .map {
                $0.replacingOccurrences(of: "\u{0001}", with: ".")
                  .replacingOccurrences(of: "\u{0002}", with: ":")
            }
    }

    private static let detokBeforePunctRegex = try! NSRegularExpression(pattern: "\\s+([.,!?;:\\)\\]%])")
    private static let detokAfterOpenRegex = try! NSRegularExpression(pattern: "([(\\[])\\s+")
    private static let detokQuotesRegex = try! NSRegularExpression(pattern: "\"\\s+([^\"]+?)\\s+\"")
    private static let detokSuffixRegex = try! NSRegularExpression(pattern: "\\s+('(?:s|m|re|ve|ll|d))\\b", options: .caseInsensitive)
    private static let detokNtRegex = try! NSRegularExpression(pattern: "\\s+(n't)\\b", options: .caseInsensitive)

    /// Rejoins GECToR tokens back into clean prose matching `detokenize_ptb`.
    static func detokenizeGECToRLine(_ tokens: [String]) -> String {
        var s = tokens.joined(separator: " ")
        let replacements: [(NSRegularExpression, String)] = [
            (detokBeforePunctRegex, "$1"),
            (detokAfterOpenRegex, "$1"),
            (detokQuotesRegex, "\"$1\""),
            (detokSuffixRegex, "$1"),
            (detokNtRegex, "$1"),
        ]
        for (regex, template) in replacements {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
