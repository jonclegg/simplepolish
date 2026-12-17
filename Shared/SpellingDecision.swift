import Foundation

/// Chooses the replacement for one word the keyboard looks at: a word the
/// model tagged `$SPELL` or gave some chance of being misspelled, or one
/// Apple's spell checker flagged.
///
/// `EditTaggerRunner.applySpelling` gathers the candidates and what the model
/// says about each, as `features` in `scripts/training/combine.py` does.
/// This type turns them into the numbers a small network scores, as `vector`
/// and `choices` in `scripts/training/ranker_experiment.py` do. The network
/// ships in the model bundle as `spelling_ranker.json`. A new signal is a new
/// property here, a new entry in `numbers(for:rank:)` and a refitted network.
struct SpellingDecision {
    /// The average of several small networks, each 49 numbers -> tanh layer -> one score.
    struct Ranker: Decodable {
        struct Network: Decodable {
            let firstWeights: [[Double]]
            let firstBiases: [Double]
            let secondWeights: [[Double]]
            let secondBiases: [Double]

            enum CodingKeys: String, CodingKey {
                case firstWeights = "a_weight"
                case firstBiases = "a_bias"
                case secondWeights = "b_weight"
                case secondBiases = "b_bias"
            }

            func score(_ numbers: [Double]) -> Double {
                var score = secondBiases[0]
                for (unit, weights) in firstWeights.enumerated() {
                    var sum = firstBiases[unit]
                    for (weight, number) in zip(weights, numbers) { sum += weight * number }
                    score += secondWeights[0][unit] * tanh(sum)
                }
                return score
            }
        }

        /// The best candidate replaces the typed word when it scores above this.
        let bar: Double
        /// Stage-1 pre-ranker networks that score candidates before in-place verification.
        let preNetworks: [Network]
        let networks: [Network]

        enum CodingKeys: String, CodingKey {
            case bar
            case preNetworks = "pre_nets"
            case networks = "nets"
        }

        private static func areWellFormed(_ networks: [Network]) -> Bool {
            !networks.isEmpty && networks.allSatisfy { network in
                !network.firstWeights.isEmpty && network.firstWeights.allSatisfy { $0.count == SpellingDecision.numberCount }
                    && network.firstBiases.count == network.firstWeights.count
                    && network.secondWeights.count == 1 && network.secondWeights[0].count == network.firstWeights.count
                    && network.secondBiases.count == 1
            }
        }

        /// Reads `spelling_ranker.json`, refusing a file whose networks are missing or
        /// not the shape `numbers(for:rank:)` feeds, so a bad bundle fails when it loads.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bar = try container.decode(Double.self, forKey: .bar)
            preNetworks = try container.decode([Network].self, forKey: .preNetworks)
            networks = try container.decode([Network].self, forKey: .networks)
            guard Self.areWellFormed(preNetworks) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .preNetworks, in: container,
                    debugDescription: "Expected at least one pre-ranker network scoring \(SpellingDecision.numberCount) numbers")
            }
            guard Self.areWellFormed(networks) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .networks, in: container,
                    debugDescription: "Expected at least one network scoring \(SpellingDecision.numberCount) numbers")
            }
        }

        func preScore(_ numbers: [Double]) -> Double {
            preNetworks.reduce(0) { $0 + $1.score(numbers) } / Double(preNetworks.count)
        }

        func score(_ numbers: [Double]) -> Double {
            networks.reduce(0) { $0 + $1.score(numbers) } / Double(networks.count)
        }
    }

    /// How well a word fits where the typed word was blanked out: the mean
    /// log-probability of its vocabulary pieces, and how many there are.
    struct Blank {
        let score: Double
        let pieces: Int
    }

    /// What the model says of the sentence with a candidate put in: the
    /// log-probabilities that the word should be kept, that it is no error,
    /// and that every other word is no error (summed).
    struct InPlace {
        let keepTag: Double
        let noError: Double
        let noErrorElsewhere: Double
    }

    struct Candidate {
        let word: String
        /// The model's log-probability of the word at the typed word's place; nil when it is more than one vocabulary piece.
        let modelScore: Double?
        /// Its place among Apple's guesses, 0 for the first; nil when Apple didn't guess it.
        var appleRank: Int?
        /// Among the model's likeliest words at the typed word's place.
        let isModelWord: Bool
        /// From the word list, a letter or two from the typed word.
        let isNearbyWord: Bool
        var likeness = 0.0
        /// How common the word list says it is (Zipf scale); nil when it isn't listed.
        var common: Double?
        var blank: Blank?
        var inPlace: InPlace?
    }

    let typed: String
    let taggedByModel: Bool
    let flaggedByApple: Bool
    /// Log-probabilities at the typed word: the `$SPELL` tag, the error flag, the `$KEEP` tag.
    let spellTag: Double
    let errorFlag: Double
    let keepTag: Double
    /// The summed log-probability that every other word is no error.
    let noErrorElsewhere: Double
    /// The model's log-probability of the typed word itself; nil when it is more than one vocabulary piece.
    let typedWordScore: Double?
    let common: Double?
    var blank: Blank?
    /// In the order they were found, which the network sees as a candidate's rank.
    private(set) var candidates: [Candidate] = []

    init(typed: String, taggedByModel: Bool, flaggedByApple: Bool, spellTag: Double, errorFlag: Double, keepTag: Double,
         noErrorElsewhere: Double, typedWordScore: Double?, common: Double?) {
        self.typed = typed
        self.taggedByModel = taggedByModel
        self.flaggedByApple = flaggedByApple
        self.spellTag = spellTag
        self.errorFlag = errorFlag
        self.keepTag = keepTag
        self.noErrorElsewhere = noErrorElsewhere
        self.typedWordScore = typedWordScore
        self.common = common
    }

    func contains(_ word: String) -> Bool {
        candidates.contains { $0.word == word }
    }

    mutating func addModelWord(_ word: String, score: Double) {
        guard !contains(word) else { return }
        candidates.append(Candidate(word: word, modelScore: score, appleRank: nil, isModelWord: true, isNearbyWord: false))
    }

    mutating func addAppleGuess(_ word: String, rank: Int, score: Double?) {
        if let index = candidates.firstIndex(where: { $0.word == word }) {
            candidates[index].appleRank = rank
        } else {
            candidates.append(Candidate(word: word, modelScore: score, appleRank: rank, isModelWord: false, isNearbyWord: false))
        }
    }

    mutating func addNearbyWord(_ word: String, score: Double?) {
        guard !contains(word) else { return }
        candidates.append(Candidate(word: word, modelScore: score, appleRank: nil, isModelWord: false, isNearbyWord: true))
    }

    mutating func update(_ index: Int, _ change: (inout Candidate) -> Void) {
        change(&candidates[index])
    }

    /// Minimum Stage-1 pre-ranker score for any candidate to merit an in-place forward pass.
    private static let minimumPreScoreForInPlace = -4.0
    /// Margin above the runner-up where only the top Stage-1 candidate needs in-place confirmation.
    private static let singleCandidatePreMargin = 3.0
    /// Maximum in-place passes for ambiguous words when dynamic pruning is enabled.
    private static let prunedInPlaceLimit = 4

    /// Computes the Stage-1 pre-ranker plan before any in-place forward pass runs,
    /// returning the primary candidates to evaluate and (when dynamic pruning selects
    /// a single clear leader) the secondary runners-up to evaluate only if that leader
    /// fails Stage-2 confirmation.
    func inPlaceCandidatePlan(using ranker: Ranker, most: Int, prune: Bool = true) -> (primary: [Int], fallback: [Int]) {
        guard most > 0 else { return ([], []) }
        let lowerTyped = typed.lowercased()
        var scored: [(index: Int, score: Double)] = []
        scored.reserveCapacity(candidates.count)
        var rank = 0
        for (index, candidate) in candidates.enumerated() {
            if candidate.word.lowercased() == lowerTyped { continue }
            scored.append((index, ranker.preScore(numbers(for: candidate, rank: rank))))
            rank += 1
        }
        guard !scored.isEmpty else { return ([], []) }
        scored.sort { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.index < right.index
        }
        guard prune else {
            return (scored.prefix(most).map(\.index), [])
        }
        let top = scored[0]
        if top.score < Self.minimumPreScoreForInPlace { return ([], []) }
        let limit = min(most, Self.prunedInPlaceLimit)
        if scored.count == 1 || (top.score - scored[1].score) >= Self.singleCandidatePreMargin {
            let fallback = limit > 1 ? scored.dropFirst().prefix(limit - 1).map(\.index) : []
            return ([top.index], fallback)
        }
        return (scored.prefix(limit).map(\.index), [])
    }

    /// Uses the Stage-1 pre-ranker to pick the strongest candidates worth a
    /// Core ML forward pass with the candidate substituted into the sentence.
    /// When `prune` is true (live inference), skips clearly hopeless words, confirms
    /// clear winners in 1 pass, and caps ambiguous words at 4 passes.
    func candidatesToTryInPlace(using ranker: Ranker, most: Int, prune: Bool = true) -> [Int] {
        inPlaceCandidatePlan(using: ranker, most: most, prune: prune).primary
    }

    /// Secondary candidates to evaluate in place when a single Stage-1 clear winner
    /// fails Stage-2 in-place confirmation.
    func fallbackCandidatesToTryInPlace(using ranker: Ranker, most: Int) -> [Int] {
        inPlaceCandidatePlan(using: ranker, most: most, prune: true).fallback
    }

    /// Zero-based rank of the candidate at `candidateIndex` among non-typed candidates.
    func rankOfCandidate(at candidateIndex: Int) -> Int {
        let lowerTyped = typed.lowercased()
        var rank = 0
        for index in 0..<candidateIndex {
            if candidates[index].word.lowercased() != lowerTyped {
                rank += 1
            }
        }
        return rank
    }

    /// How many numbers `numbers(for:rank:)` gives the network.
    static let numberCount = 49

    /// What the network scores for one candidate. The first 40 match `vector` in
    /// ranker_experiment.py; 40..42 add QWERTY keyboard distance and consonant sound;
    /// 43..48 add inflection suffix match, hyphenation, lexicon-without-Apple real-word
    /// status, US/UK dialect variant cues, and capitalized proper-noun swap cues.
    func numbers(for candidate: Candidate, rank: Int) -> [Double] {
        let lowerTyped = typed.lowercased()
        let lowerCandidate = candidate.word.lowercased()
        let typedLetters = Array(lowerTyped.unicodeScalars)
        let letters = Array(lowerCandidate.unicodeScalars)
        let appleRank = candidate.appleRank
        func flag(_ condition: Bool) -> Double { condition ? 1 : 0 }
        var numbers = [
            (candidate.modelScore ?? 0) / 10, flag(candidate.modelScore == nil), candidate.likeness,
            flag(appleRank == 0), flag((appleRank ?? 0) > 0), Double(min(appleRank ?? 8, 8)) / 8,
            (candidate.common ?? 0) / 7, flag(candidate.common == nil),
            spellTag / 10, errorFlag / 10,
            (typedWordScore ?? 0) / 10, flag(typedWordScore == nil),
            flag(common != nil), (common ?? 0) / 7,
            flag(taggedByModel), flag(flaggedByApple),
            Double(typedLetters.count) / 10, Double(letters.count - typedLetters.count) / 5,
            flag(typedLetters.first == letters.first), flag(typedLetters.last == letters.last),
            log1p(Double(rank)) / 5, ((candidate.modelScore ?? -12) - (typedWordScore ?? -12)) / 10,
            flag(typed.first?.isUppercase == true),
            flag(typedLetters.sorted { $0.value < $1.value } == letters.sorted { $0.value < $1.value }),
            flag(candidate.isNearbyWord), flag(candidate.isModelWord),
        ]
        numbers += [
            (candidate.blank?.score ?? 0) / 10, flag(candidate.blank == nil), Double(candidate.blank?.pieces ?? 7) / 5,
            (blank?.score ?? 0) / 10, Double(blank?.pieces ?? 7) / 5,
            ((candidate.blank?.score ?? -12) - (blank?.score ?? -12)) / 10,
        ]
        if let inPlace = candidate.inPlace {
            numbers += [1, inPlace.keepTag / 5, inPlace.noError / 5, (inPlace.noErrorElsewhere - noErrorElsewhere) / 5,
                        (inPlace.keepTag - keepTag) / 5]
        } else {
            numbers += [0, 0, 0, 0, 0]
        }
        numbers.append(keepTag / 5)
        numbers += [Double(Self.sharedStart(typedLetters.reversed(), letters.reversed())) / 4,
                    Double(Self.sharedStart(typedLetters, letters)) / 4]
        let keyboardDistance = SpellingEngine.qwertyDamerauDistance(lowerTyped, lowerCandidate, maxCost: 6.0)
        let normalizedKeyboardDistance = keyboardDistance / Double(max(typedLetters.count, letters.count, 1))
        let typedPhonetic = SpellingEngine.phoneticKey(lowerTyped)
        let samePhonetic = !typedPhonetic.isEmpty && typedPhonetic == SpellingEngine.phoneticKey(lowerCandidate)
        numbers += [min(keyboardDistance, 6.0) / 6.0, min(normalizedKeyboardDistance, 1.0), flag(samePhonetic)]
        let sameInflection = Self.inflectionSuffixClass(lowerTyped) == Self.inflectionSuffixClass(lowerCandidate)
        let isValidHyphenated = lowerTyped.contains("-") && !flaggedByApple
        let realWordWithoutApple = common != nil && !flaggedByApple
        let americanizedTyped = Self.americanizedForm(lowerTyped)
        let americanizedCandidate = Self.americanizedForm(lowerCandidate)
        let isDialectVariant = lowerTyped != lowerCandidate && americanizedTyped == americanizedCandidate
        let isBritishCandidate = americanizedCandidate != lowerCandidate && americanizedTyped == lowerTyped
        let isCapitalizedProperNounSwap = typed.first?.isUppercase == true && candidate.word.first?.isUppercase == true && common == nil
        numbers += [
            flag(sameInflection),
            flag(isValidHyphenated),
            flag(realWordWithoutApple),
            flag(isDialectVariant),
            flag(isBritishCandidate),
            flag(isCapitalizedProperNounSwap),
        ]
        return numbers
    }

    private static func inflectionSuffixClass(_ lower: String) -> Int {
        if lower.count >= 5, lower.hasSuffix("ing") { return 1 }
        if lower.count >= 4, lower.hasSuffix("ed") { return 2 }
        if lower.count >= 4, lower.hasSuffix("es") { return 3 }
        if lower.count >= 4, lower.hasSuffix("s"),
           !lower.hasSuffix("ss"), !lower.hasSuffix("us"), !lower.hasSuffix("is") { return 3 }
        if lower.count >= 5, lower.hasSuffix("ly") { return 4 }
        return 0
    }

    private static let britishToAmericanExact: [String: String] = [
        "defence": "defense", "offence": "offense", "licence": "license", "licences": "licenses",
        "programme": "program", "programmes": "programs", "catalogue": "catalog", "catalogues": "catalogs",
        "dialogue": "dialog", "dialogues": "dialogs", "analogue": "analog", "analogues": "analogs",
        "grey": "gray", "cheque": "check", "cheques": "checks", "tyre": "tire", "tyres": "tires",
        "jewellery": "jewelry", "centre": "center", "centres": "centers", "metre": "meter", "metres": "meters",
        "theatre": "theater", "theatres": "theaters", "litre": "liter", "litres": "liters",
        "fibre": "fiber", "fibres": "fibers", "calibre": "caliber", "sombre": "somber", "spectre": "specter",
        "travelling": "traveling", "travelled": "traveled", "traveller": "traveler", "travellers": "travelers",
        "cancelled": "canceled", "cancelling": "canceling", "modelling": "modeling", "modelled": "modeled",
        "labelled": "labeled", "labelling": "labeling", "counselled": "counseled", "counselling": "counseling",
        "marvellous": "marvelous", "skilful": "skillful", "fulfil": "fulfill", "enrolment": "enrollment",
        "aeroplane": "airplane", "aeroplanes": "airplanes", "aluminium": "aluminum", "paediatric": "pediatric",
    ]

    private static let britishOurRoots: [String] = [
        "favour", "behaviour", "colour", "honour", "humour", "labour",
        "neighbour", "flavour", "rumour", "harbour", "endeavour", "odour", "armour",
        "vigour", "valour", "parlour", "savour", "clamour", "vapour", "splendour", "fervour", "candour",
    ]

    /// Stems ending in `-is` where `-ise`/`-ised`/`-ising`/`-ises` is standard in both US and UK English.
    private static let nonBritishIseStems: [String] = [
        "compromis", "enterpris", "advertis", "supervis", "exercis", "surpris",
        "disguis", "franchis", "merchandis", "otherwis", "likewis", "clockwis",
        "televis", "improvis", "revis", "devis", "advis", "promis", "premis",
        "sunris", "upris", "compris", "chastis", "expertis", "treatis", "despis",
    ]

    private static let britishIseSuffixes: [(String, String)] = [
        ("ised", "ized"), ("ising", "izing"), ("ises", "izes"), ("ise", "ize"), ("isation", "ization"),
    ]

    static func americanizedForm(_ lower: String) -> String {
        if let mapped = britishToAmericanExact[lower] { return mapped }
        for root in britishOurRoots where lower.hasPrefix(root) {
            return root.replacingOccurrences(of: "our", with: "or") + lower.dropFirst(root.count)
        }
        if lower.count >= 7 {
            for (british, american) in britishIseSuffixes where lower.hasSuffix(british) {
                let stem = String(lower.dropLast(british.count)) + "is"
                if stem == "aris" || nonBritishIseStems.contains(where: { stem.hasSuffix($0) }) {
                    return lower
                }
                return String(lower.dropLast(british.count)) + american
            }
        }
        return lower
    }

    static func isDialectVariant(_ firstLower: String, _ secondLower: String) -> Bool {
        firstLower != secondLower && americanizedForm(firstLower) == americanizedForm(secondLower)
    }

    /// How many letters two words share at the start, up to four.
    private static func sharedStart(_ first: [Unicode.Scalar], _ second: [Unicode.Scalar]) -> Int {
        zip(first, second).prefix(4).prefix { $0 == $1 }.count
    }

    /// Every candidate but the typed word itself, with its score, in rank order.
    /// A change of capitals only is not a spelling fix.
    func scores(ranker: Ranker) -> [(candidate: Candidate, score: Double)] {
        candidates.filter { $0.word.lowercased() != typed.lowercased() }.enumerated().map { rank, candidate in
            (candidate, ranker.score(numbers(for: candidate, rank: rank)))
        }
    }

    /// The word to write instead, capitalized like the typed one, or nil to leave it.
    func replacement(ranker: Ranker) -> String? {
        var best: (candidate: Candidate, score: Double)?
        for (candidate, score) in scores(ranker: ranker) where best == nil || score > best!.score {
            best = (candidate, score)
        }
        guard let best, best.score > ranker.bar else { return nil }
        // Preserve valid British/American dialect spellings (e.g., "favours", "colour", "metres").
        if common != nil && !flaggedByApple
            && Self.isDialectVariant(typed.lowercased(), best.candidate.word.lowercased()) {
            return nil
        }
        // When the model finds the typed word itself likelier with other capitals
        // ("sunday", "Sunday"), the word is spelled right; capitals are decided later.
        let sameLetters = candidates.filter { $0.word != typed && $0.word.lowercased() == typed.lowercased() }.compactMap(\.modelScore)
        if let likeliest = sameLetters.max(), likeliest > best.candidate.modelScore ?? -.infinity { return nil }
        return Self.capitalized(best.candidate.word, like: typed)
    }

    static func capitalized(_ word: String, like typed: String) -> String {
        guard typed.first?.isUppercase == true, word.first?.isLowercase == true else { return word }
        return word.prefix(1).uppercased() + word.dropFirst()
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

extension String {
    /// Python's `str.isalpha`: not empty, and every character a letter.
    var isAllLetters: Bool {
        !isEmpty && unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
            default: false
            }
        }
    }
}
