import XCTest
@testable import SimplePolish

final class PolishFidelityTests: XCTestCase {
    func testLikenessMatchesPythonDifflib() {
        // difflib.SequenceMatcher(None, a.lower(), b.lower(), autojunk=False).ratio()
        for (typed, word, ratio) in [("abanden", "abandon", 0.8571428571428571), ("Acheive", "achieve", 0.8571428571428571),
                                     ("alot", "a lot", 0.8888888888888888), ("abcd", "bcda", 0.75),
                                     ("andere", "answer", 0.6666666666666666), ("tehre", "there", 0.8),
                                     ("mississipi", "Mississippi", 0.9523809523809523), ("", "x", 0)] {
            XCTAssertEqual(SpellingDecision.likeness(typed, word), ratio, accuracy: 1e-12, "\(typed) \(word)")
        }
    }

    /// The numbers `vector` in scripts/training/ranker_experiment.py gives for the same word and candidates.
    func testSpellingNumbersMatchThePythonReference() {
        var decision = SpellingDecision(typed: "Recieve", taggedByModel: true, flaggedByApple: true, spellTag: -0.2, errorFlag: -0.1,
                                        keepTag: -3, noErrorElsewhere: -0.4, typedWordScore: nil, common: 2.75)
        decision.blank = SpellingDecision.Blank(score: -9.5, pieces: 3)
        decision.addModelWord("receive", score: -2)
        decision.addAppleGuess("receive", rank: 0, score: -2)
        decision.addNearbyWord("relieved", score: nil)
        decision.update(0) { candidate in
            candidate.likeness = SpellingDecision.likeness("Recieve", "receive")
            candidate.common = 4.9
            candidate.blank = SpellingDecision.Blank(score: -1.5, pieces: 1)
            candidate.inPlace = SpellingDecision.InPlace(keepTag: -0.05, noError: -0.02, noErrorElsewhere: -0.3)
        }
        decision.update(1) { $0.likeness = SpellingDecision.likeness("Recieve", "relieved") }
        let expected: [[Double]] = [
            [-0.2, 0.0, 0.857143, 1.0, 0.0, 0.0, 0.7, 0.0, -0.02, -0.01, 0.0, 1.0, 1.0, 0.392857, 1.0, 1.0, 0.7, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0,
             1.0, 0.0, 1.0, -0.15, 0.0, 0.2, -0.95, 0.6, 0.8, 1.0, -0.01, -0.004, 0.02, 0.59, -0.6, 0.5, 0.75, 0.075, 0.064286, 1.0,
             1.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            [0.0, 1.0, 0.8, 0.0, 0.0, 1.0, 0.0, 1.0, -0.02, -0.01, 0.0, 1.0, 1.0, 0.392857, 1.0, 1.0, 0.7, 0.2, 1.0, 0.0, 0.277259, 0.0, 1.0,
             0.0, 1.0, 0.0, 0.0, 1.0, 1.4, -0.95, 0.6, -0.25, 0.0, 0.0, 0.0, 0.0, 0.0, -0.6, 0.0, 0.5, 0.316667, 0.2375, 0.0,
             0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        ]
        for (candidate, (rank, numbers)) in zip(decision.candidates, zip([0, 3], expected)) {
            let found = decision.numbers(for: candidate, rank: rank)
            XCTAssertEqual(found.count, numbers.count)
            for (position, (one, other)) in zip(found, numbers).enumerated() {
                XCTAssertEqual(one, other, accuracy: 1e-6, "\(candidate.word), number \(position)")
            }
        }
    }

    func testTheBestCandidateMustBeatTheBar() throws {
        // One network of one unit that looks only at likeness (the third number).
        let weights = (0..<SpellingDecision.numberCount).map { $0 == 2 ? "1" : "0" }.joined(separator: ",")
        func ranker(bar: Double) throws -> SpellingDecision.Ranker {
            let net = #"{"a_weight": [[\#(weights)]], "a_bias": [0], "b_weight": [[2]], "b_bias": [0.5]}"#
            return try JSONDecoder().decode(SpellingDecision.Ranker.self, from: Data("""
                {"bar": \(bar), "pre_nets": [\(net)], "nets": [\(net)]}
                """.utf8))
        }
        var decision = SpellingDecision(typed: "Teh", taggedByModel: true, flaggedByApple: false, spellTag: 0, errorFlag: 0,
                                        keepTag: 0, noErrorElsewhere: 0, typedWordScore: nil, common: nil)
        for word in ["Teh", "teh", "ten", "the"] { decision.addModelWord(word, score: -1) }
        for index in 0..<4 { decision.update(index) { $0.likeness = SpellingDecision.likeness("Teh", $0.word) } }
        let rankZero = try ranker(bar: 0)
        let scores = decision.scores(ranker: rankZero)
        XCTAssertEqual(scores.map(\.candidate.word), ["ten", "the"])
        XCTAssertEqual(scores[0].score, 0.5 + 2 * tanh(2.0 / 3), accuracy: 1e-12)
        // Equal scores: the first found wins. It is capitalized like the typed word.
        XCTAssertEqual(decision.replacement(ranker: rankZero), "Ten")
        XCTAssertNil(try decision.replacement(ranker: ranker(bar: 0.5 + 2 * tanh(2.0 / 3))))
        XCTAssertEqual(decision.candidatesToTryInPlace(using: rankZero, most: 1).map { decision.candidates[$0].word }, ["ten"])

        // The model finds "Sunday" likelier than "Saturday": the word is spelled right, and capitals are decided later.
        var weekday = SpellingDecision(typed: "sunday", taggedByModel: true, flaggedByApple: true, spellTag: 0, errorFlag: 0,
                                       keepTag: 0, noErrorElsewhere: 0, typedWordScore: nil, common: nil)
        weekday.addModelWord("Sunday", score: -0.1)
        weekday.addModelWord("Saturday", score: -2)
        weekday.update(1) { $0.likeness = SpellingDecision.likeness("sunday", "Saturday") }
        XCTAssertEqual(try weekday.scores(ranker: ranker(bar: 0)).map(\.candidate.word), ["Saturday"])
        XCTAssertNil(try weekday.replacement(ranker: ranker(bar: 0)))
    }

    func testNearbyWordsShareLettersAfterTakingAFewOut() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ["the", "tech", "ten", "them", "he", "th", "other", "tea", "teeth", "e", "at", "receive", "relieve", "recipe", "believe",
             "receiver", "receives", "deceive", "recite"].map { "\($0)\t4\t1" }.joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        // What `features` in scripts/training/combine.py finds through its table of shortened forms.
        XCTAssertEqual(engine.nearbyWords("teh"), ["tea", "tech", "teeth", "ten", "th", "the"])
        XCTAssertEqual(engine.nearbyWords("recieve"),
                       ["believe", "deceive", "receive", "receiver", "receives", "recipe", "recite", "relieve"])
        XCTAssertEqual(engine.listedFrequency("the"), 4)
        XCTAssertNil(engine.listedFrequency("teh"))
    }

    func testKeyboardAndContractionCandidatesCatchSevereTypos() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ["pricing", "houston", "reconfigure", "traffic", "elections", "agreed"].map { "\($0)\t4.5\t1" }.joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        XCTAssertTrue(engine.keyboardAndPhoneticCandidates(for: "procomg").contains("pricing"))
        XCTAssertTrue(engine.keyboardAndPhoneticCandidates(for: "huoudtin").contains("houston"))
        XCTAssertTrue(engine.keyboardAndPhoneticCandidates(for: "reconfigurations").contains("reconfigure"))
        XCTAssertTrue(engine.nearbyContractions(for: "hantent").contains("haven't"))
        XCTAssertTrue(engine.nearbyContractions(for: "dont't").contains("didn't"))
    }

    func testCandidatesToTryInPlaceRespectsPreRankerTypedAndZeroLimit() throws {
        // Distinct networks prove Stage 1 uses `pre_nets` (column 3: Apple rank-0 flag)
        // rather than `nets` (column 0: modelScore, which prefers "promo" over "pricing").
        let preWeights = (0..<SpellingDecision.numberCount).map { $0 == 3 ? "1" : "0" }.joined(separator: ",")
        let finalWeights = (0..<SpellingDecision.numberCount).map { $0 == 0 ? "1" : "0" }.joined(separator: ",")
        let preNet = #"{"a_weight": [[\#(preWeights)]], "a_bias": [0], "b_weight": [[2]], "b_bias": [0]}"#
        let finalNet = #"{"a_weight": [[\#(finalWeights)]], "a_bias": [0], "b_weight": [[2]], "b_bias": [0]}"#
        let ranker = try JSONDecoder().decode(SpellingDecision.Ranker.self, from: Data("""
            {"bar": 0, "pre_nets": [\(preNet)], "nets": [\(finalNet)]}
            """.utf8))
        var decision = SpellingDecision(typed: "procomg", taggedByModel: true, flaggedByApple: true, spellTag: 0, errorFlag: 0,
                                        keepTag: 0, noErrorElsewhere: 0, typedWordScore: nil, common: nil)
        // Insert typed word and lower-ranked Apple guesses before Apple's rank-0 guess.
        decision.addModelWord("procomg", score: -1)
        decision.addModelWord("promo", score: -0.1)
        decision.addModelWord("probing", score: -3)
        decision.addModelWord("pruning", score: -4)
        decision.addAppleGuess("promo", rank: 3, score: -0.1)
        decision.addAppleGuess("probing", rank: 2, score: -3)
        decision.addAppleGuess("pruning", rank: 1, score: -4)
        decision.addAppleGuess("pricing", rank: 0, score: -9)

        XCTAssertEqual(decision.candidatesToTryInPlace(using: ranker, most: 0), [])
        let picked = decision.candidatesToTryInPlace(using: ranker, most: 3).map { decision.candidates[$0].word }
        XCTAssertEqual(picked.first, "pricing")
        XCTAssertFalse(picked.contains("procomg"))
        XCTAssertEqual(decision.scores(ranker: ranker).first?.candidate.word, "promo")
    }

    func testDigitSlipAndSpellCheckableTokens() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // Pack >12 words near "soace" so first-letter fuzzy expansion would crowd out exact "space"
        // unless direct 1-key replacements are collected first.
        let words = [
            "space", "soak", "soaks", "soap", "soaps", "soar", "soars", "soared", "sauce", "sauces",
            "source", "sources", "soothe", "solace", "slate", "stage", "state", "stale", "scale",
            "dayne",
        ]
        try words.map { $0 == "dayne" ? "\($0)\t2.0\t1" : "\($0)\t4.5\t1" }.joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        XCTAssertEqual(engine.digitSlipCandidates(for: "s0ace").first, "space")
        XCTAssertEqual(engine.digitSlipCandidates(for: "dayn3").first, "dayne")
        XCTAssertEqual(engine.digitSlipCandidates(for: "dayn\u{0663}"), [])

        XCTAssertTrue(SpellingEngine.isSpellCheckableToken("hello"))
        XCTAssertTrue(SpellingEngine.isSpellCheckableToken("well-known"))
        XCTAssertTrue(SpellingEngine.isSpellCheckableToken("I'il"))
        XCTAssertTrue(SpellingEngine.isSpellCheckableToken("Dayn3"))
        for rejected in ["-", "--", "'", "''", "-word", "word-", "a--b", "'word", "word'", "step12"] {
            XCTAssertFalse(SpellingEngine.isSpellCheckableToken(rejected), rejected)
        }
    }

    func testListedFrequencyAndTitleAbbreviations() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ["well\t5.0\t1", "known\t4.5\t1", "dog\t4.2\t1", "that\t6.0\t1", "st\t5.8\t1", "in\t6.5\t1", "the\t7.0\t1"]
            .joined(separator: "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        XCTAssertEqual(engine.listedFrequency("well-known"), 4.5)
        XCTAssertNil(engine.listedFrequency("wel-known"))
        XCTAssertEqual(try XCTUnwrap(engine.listedFrequency("dog's")), 3.7, accuracy: 1e-5)
        XCTAssertNotNil(engine.listedFrequency("haven't"))
        // Title abbreviations ("st", "mr", "ms", "dr") must not trigger boundary-word splits like "thatst" -> "that st".
        XCTAssertTrue(engine.missingSpaces(in: "we saw thatst today", appleMap: [:]).isEmpty)
        XCTAssertEqual(engine.missingSpaces(in: "we are inthe room", appleMap: [:]).first?.split, "in the")
    }

    func testSoundPairs() {
        XCTAssertTrue(SpellingEngine.soundPair("flour", "flower"))
        XCTAssertTrue(SpellingEngine.soundPair("flower", "flour"))
    }

    func testDialectVariantsPreservedAndDynamicPruning() throws {
        XCTAssertTrue(SpellingDecision.isDialectVariant("favours", "favors"))
        XCTAssertTrue(SpellingDecision.isDialectVariant("computerised", "computerized"))
        XCTAssertTrue(SpellingDecision.isDialectVariant("programmes", "programs"))
        XCTAssertFalse(SpellingDecision.isDialectVariant("surprise", "surprize"))
        XCTAssertEqual(SpellingDecision.americanizedForm("surprising"), "surprising")
        XCTAssertEqual(SpellingDecision.americanizedForm("surprises"), "surprises")
        XCTAssertEqual(SpellingDecision.americanizedForm("advertising"), "advertising")
        XCTAssertEqual(SpellingDecision.americanizedForm("arising"), "arising")
        XCTAssertEqual(SpellingDecision.americanizedForm("summarising"), "summarizing")

        let zeroWeights = (0..<SpellingDecision.numberCount).map { _ in "0" }.joined(separator: ",")
        let hopelessNet = #"{"a_weight": [[\#(zeroWeights)]], "a_bias": [0], "b_weight": [[1]], "b_bias": [-5.0]}"#
        let highNet = #"{"a_weight": [[\#(zeroWeights)]], "a_bias": [0], "b_weight": [[1]], "b_bias": [4.0]}"#
        let hopelessRanker = try JSONDecoder().decode(SpellingDecision.Ranker.self, from: Data("""
            {"bar": 0, "pre_nets": [\(hopelessNet)], "nets": [\(highNet)]}
            """.utf8))
        var decision = SpellingDecision(typed: "favours", taggedByModel: true, flaggedByApple: false, spellTag: 0, errorFlag: 0,
                                        keepTag: 0, noErrorElsewhere: 0, typedWordScore: nil, common: 3.32)
        decision.addModelWord("favors", score: -1)
        // Dynamic pruning skips hopeless pre-ranker scores (< -4.0), while unpruned keeps them.
        XCTAssertEqual(decision.candidatesToTryInPlace(using: hopelessRanker, most: 8, prune: true), [])
        XCTAssertEqual(decision.candidatesToTryInPlace(using: hopelessRanker, most: 8, prune: false).count, 1)
        // Valid British spelling in lexicon & unflagged by Apple must not be flipped to American English.
        XCTAssertNil(decision.replacement(ranker: hopelessRanker))

        // Clear-winner plan returns 1 primary candidate + runners-up as fallback, all computed before mutation.
        let appleRank0Weights = (0..<SpellingDecision.numberCount).map { $0 == 3 ? "1" : "0" }.joined(separator: ",")
        let clearLeaderPreNet = #"{"a_weight": [[\#(appleRank0Weights)]], "a_bias": [0], "b_weight": [[5]], "b_bias": [0]}"#
        let clearLeaderRanker = try JSONDecoder().decode(SpellingDecision.Ranker.self, from: Data("""
            {"bar": 0, "pre_nets": [\(clearLeaderPreNet)], "nets": [\(highNet)]}
            """.utf8))
        var clearDecision = SpellingDecision(typed: "lapsus", taggedByModel: true, flaggedByApple: true, spellTag: 0, errorFlag: 0,
                                             keepTag: 0, noErrorElsewhere: 0, typedWordScore: nil, common: nil)
        clearDecision.addAppleGuess("lapses", rank: 0, score: -1)
        clearDecision.addModelWord("lapse", score: -2)
        clearDecision.addModelWord("laps", score: -3)
        let plan = clearDecision.inPlaceCandidatePlan(using: clearLeaderRanker, most: 8, prune: true)
        XCTAssertEqual(plan.primary.map { clearDecision.candidates[$0].word }, ["lapses"])
        XCTAssertEqual(plan.fallback.map { clearDecision.candidates[$0].word }, ["lapse", "laps"])
    }

    func testMorphologicalAndPluralForms() {
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "life"), "lives")
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "city"), "cities")
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "illness"), "illnesses")
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "child"), "children")
        XCTAssertEqual(EditTaggerRunner.singularForm(of: "lives"), "life")
        XCTAssertEqual(EditTaggerRunner.singularForm(of: "children"), "child")

        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("use", "using"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("need", "needed"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("tired", "tiring"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("specially", "special"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("recreation", "recreational"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("elevenish", "eleven"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("homeless", "home"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("way", "was"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("die", "did"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("day", "dad"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("smh", "shut"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("best", "favourite"))
    }

    func testApostrophesRespectNamesAndIdentifiers() {
        let text = "Hes coming with Sam Hes. Ask @hes about hes-test and hes@example.org."
        XCTAssertEqual(SpellingEngine.restoreMissingApostrophes(in: text),
                       "He's coming with Sam Hes. Ask @hes about hes-test and hes@example.org.")
    }

    func testCasingAndContractions() {
        XCTAssertEqual(SpellingEngine.postPolish("eQuill is on Iphone and Github's site."),
                       "eQuill is on iPhone and GitHub's site.")
        XCTAssertEqual(SpellingEngine.restoreMissingApostrophes(in: "Ive met Lee Im and iVe. I dont know."),
                       "I've met Lee Im and iVe. I don't know.")
        XCTAssertEqual(SpellingEngine.restoreMissingApostrophes(in: "If Im late, call me. Maybe Ive forgotten."),
                       "If I'm late, call me. Maybe I've forgotten.")
        XCTAssertEqual(SpellingEngine.postPolish("We sailed to Ios."), "We sailed to Ios.")
    }

    func testHesitationsAndUnits() {
        XCTAssertEqual(SpellingEngine.removingHesitations(in: "Um, we uh need umm more time."), "we need more time.")
        XCTAssertEqual(SpellingEngine.removingHesitations(in: "Ready? Um, let's go."), "Ready? let's go.")
        let text = "Uh huh. Uh oh. Uh-huh. UM won. 10 um thick. Um? Um Kulthum sang."
        XCTAssertEqual(SpellingEngine.removingHesitations(in: text), text)
        XCTAssertEqual(SpellingEngine.postPolish("A ram drank 200 ml of water."), "A ram drank 200 ml of water.")
        XCTAssertEqual(SpellingEngine.postPolish("The laptop has 8 GB of ram."), "The laptop has 8 GB of RAM.")
    }

    func testParagraphBreakAfterLink() throws {
        let literals = PolishLiterals("Visit https://example.org. Also, call me.")
        let formatted = Paragraphs.split(literals.masked, maximumSentences: 4)
        XCTAssertEqual(try literals.restored(in: formatted), "Visit https://example.org.\n\nAlso, call me.")
    }

    func testLiteralsRoundTripWithoutInterpretingTheirContents() throws {
        let address = PolishLiterals("Email uh oh@please-dont-reply.org")
        XCTAssertFalse(address.masked.contains("@"))
        XCTAssertEqual(try address.restored(in: address.masked), "Email uh oh@please-dont-reply.org")
        let text = "SP0Text 🌱 “defo” `a = b` Jo+news@example.org https://example.org/a-b/dont?x=1&y=2#id"
        let literals = PolishLiterals(text)
        XCTAssertFalse(literals.masked.contains("dont"))
        XCTAssertEqual(try literals.restored(in: "See " + literals.masked), "See " + text)
        XCTAssertThrowsError(try literals.restored(in: "SP0Text"))
        XCTAssertThrowsError(try literals.restored(in: literals.masked + " SP0Text"))
    }

    #if os(iOS)
    func testEnglishDevelopmentSet() async throws {
        struct Example: Decodable {
            let input: String
            let expected: String
        }
        try XCTSkipUnless(CleanupModel.isInstalled, "Requires the downloaded keyboard model")
        let runner = try EditTaggerRunner(bundleDirectory: CleanupModel.bundleDirectoryURL)
        for suite in ["english-development", "sentence-endings", "spelling-development"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: suite, withExtension: "json"))
            let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: url))
            XCTAssertFalse(examples.isEmpty)
            for example in examples {
                let result = try await CleanupModel.cleanCore(example.input, layout: .keepTheWriters, runner: runner)
                XCTAssertEqual(result, example.expected, example.input)
                guard suite != "english-development", !example.input.contains("\n") else { continue }
                let dictated = try await CleanupModel.cleanCore(example.input, layout: .makeParagraphs, runner: runner)
                XCTAssertEqual(dictated, example.expected, example.input)
            }
        }
    }
    #endif

    /// The keyboard pipeline, from the text field's text to what replaces it, with the installed model.
    func testMisspelledSentencesWithInstalledModel() async throws {
        try XCTSkipUnless(CleanupModel.isInstalled, "Requires the downloaded keyboard model")
        let before = Self.memoryFootprint().phys_footprint
        let runner = try EditTaggerRunner(bundleDirectory: CleanupModel.bundleDirectoryURL)
        var times: [Double] = []
        for (input, expected) in Self.misspelled {
            let started = Date()
            let result = try await CleanupModel.cleanCore(input, layout: .keepTheWriters, runner: runner)
            times.append(Date().timeIntervalSince(started) * 1000)
            XCTAssertEqual(result, expected, input)
        }
        // The test process is the whole app, so the increase is the model's share.
        let megabyte = 1_048_576.0
        let after = Self.memoryFootprint()
        print(String(format: "misspelled sentences: median %.0f ms each, footprint %.1f MB before loading, %.1f MB after, %.1f MB at its peak",
                     times.sorted()[times.count / 2], Double(before) / megabyte, Double(after.phys_footprint) / megabyte,
                     Double(after.ledger_phys_footprint_peak) / megabyte))
    }

    private static func memoryFootprint() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info
    }

    static let misspelled = [
        ("I recieved your mesage yesterday.", "I received your message yesterday."),
        ("We definately need to talk tommorow.", "We definitely need to talk tomorrow."),
        ("Thier house is beatiful.", "Their house is beautiful."),
        ("Can you beleive how quikly it went?", "Can you believe how quickly it went?"),
        ("The resturant was realy good.", "The restaurant was really good."),
        ("Please let me knwo if you have any questions.", "Please let me know if you have any questions."),
        ("She is my freind from school.", "She is my friend from school."),
        ("The weather is nice today.", "The weather is nice today."),
    ]

    func testEnglishFidelityWithInstalledModel() async throws {
        try XCTSkipUnless(CleanupModel.isInstalled, "Requires the downloaded keyboard model")
        let runner = try EditTaggerRunner(bundleDirectory: CleanupModel.bundleDirectoryURL)
        for (input, required) in Self.examples {
            let result = try await CleanupModel.cleanCore(input, layout: .keepTheWriters, runner: runner)
            for phrase in required {
                XCTAssertTrue(result.contains(phrase), "\(input) → \(result) lost \(phrase)")
            }
        }
    }

    static let examples = [
        ("Kavisha went to Taos with O'Neill and María.", ["Kavisha", "Taos", "O'Neill", "María"]),
        ("Quinley and Torvyn work at Zorvex, not Qelton.", ["Quinley", "Torvyn", "Zorvex", "not Qelton"]),
        ("I went to london with alice on thursday.", ["London", "Alice", "Thursday"]),
        ("Call Venlith tomorrow. Send venlith her notes.", ["Call Venlith", "Send Venlith"]),
        ("The river rose after the rain. Rose called me.", ["river rose", "Rose called"]),
        ("Check if Martins bag is here.", ["Martin's bag"]),
        ("Meet me at Johns Hopkins Hospital at 5.", ["Johns Hopkins Hospital", "at 5"]),
        ("I have two dogs at home.", ["two dogs at home"]),
        ("We use a cargo bike for the school run.", ["cargo bike", "school run"]),
        ("I plugged in the charger but it isn't charging.", ["plugged in", "isn't charging"]),
        ("We should of gone to summer camp.", ["should have gone", "summer camp"]),
        ("They work in real estate and public health.", ["real estate and public health"]),
        ("Our train stops in long beach.", ["stops in Long Beach"]),
        ("They moved to salt lake city last year.", ["to Salt Lake City"]),
        ("I was born on New York City.", ["born in New York City"]),
        ("I asked Professor Um to call me.", ["Professor Um to call me"]),
        ("I said uh uh when she asked.", ["said uh uh when"]),
        ("Uh uh.", ["Uh uh."]),
        ("We need more than two people, not fewer.", ["more than two people", "not fewer"]),
        ("The guide will lead us to the old lead mine.", ["will lead us", "lead mine"]),
        ("We were there. They're going to their school.", ["We were there", "They're going to their school"]),
        ("I just tell the team to go home. It works everytime!", ["I just tell", "every time"]),
        ("She wanted two tickets, not four.", ["two tickets", "not four"]),
        ("You might stay, but you must not drive.", ["might stay", "must not drive"]),
        ("We have a favourite colour and a favourite theatre.", ["favourite colour", "favourite theatre"]),
        ("Can we prepone the meeting to Tuesday?", ["prepone the meeting to Tuesday"]),
        ("How much apples did you pick today?", ["How many apples"]),
        ("How much money did you spend?", ["How much money"]),
        ("I'll bring the charcoal for the braai.", ["charcoal for the braai"]),
        ("I'll chuck the esky in the ute this arvo.", ["esky in the ute this arvo"]),
        ("We can grab some makan after class, lah.", ["makan after class, lah"]),
        ("I dont know if youre ready.", ["I don't know", "you're ready"]),
        ("send “unboxd” to jo+test@example.org", ["“unboxd”", "jo+test@example.org"]),
        ("https://example.org/a-b/zephryn?x=1&y=2", ["https://example.org/a-b/zephryn?x=1&y=2"]),
    ]
}
