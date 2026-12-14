import XCTest
@testable import SimplePolish

final class PolishFidelityTests: XCTestCase {
    func testSpellingNeedsEvidenceBeyondTheSmallDictionary() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "school\t5\t1\ntraffic\t5\t1\nspring\t5\t1\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        let candidates = engine.spellingCandidates(
            for: "Trafina saw the springbok near school in bristol despite the trafic.",
            appleMap: ["Trafina": ["Traffic"], "bristol": ["pistol", "Bristol"], "trafic": ["traffic"]]
        )
        XCTAssertEqual(candidates.map(\.word), ["bristol", "trafic"])
        XCTAssertEqual(candidates.first?.candidates, ["Bristol"])
        XCTAssertEqual(candidates.last?.candidates.first, "traffic")
    }

    func testSentencePredictionsMustBeSpelledLikeTheMisspelling() {
        XCTAssertTrue(SpellingEngine.isCloseSpelling("wate", "wait"))
        XCTAssertTrue(SpellingEngine.isCloseSpelling("lak", "lake"))
        XCTAssertFalse(SpellingEngine.isCloseSpelling("braai", "break"))
        XCTAssertFalse(SpellingEngine.isCloseSpelling("prepone", "postpone"))
        XCTAssertFalse(SpellingEngine.isCloseSpelling("wate", "late"))
    }

    func testRareAndUnflaggedWordsAreOfferedOnlyNearbyCommonWords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // "wish" and "oak" are a letter away but too rare here to be offered.
        // "with" and "dad" need a key far from the one that was typed.
        try "bak\t2.9\t0\nback\t5\t1\nlak\t2.45\t1\nlake\t4.8\t1\nwhich\t6\t1\nwith\t6\t1\nvibe\t3.94\t0\nwish\t5\t1\noak\t3.5\t1\ndad\t6\t1\n"
            .write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try SpellingEngine(lexiconURL: file)
        let candidates = engine.spellingCandidates(
            for: "Wich lak did you put it bak in with that vibe? Dav did.",
            appleMap: ["Wich": ["With", "Wish", "Which"], "lak": ["lake", "oak"], "Dav": ["Dad"]]
        )
        XCTAssertEqual(candidates.map(\.word), ["Wich", "lak", "bak"])
        XCTAssertEqual(candidates.map(\.candidates), [["which"], ["lake"], []])

        XCTAssertTrue(engine.supportsUnflaggedCorrection(of: "bak", to: "back", score: -1))
        XCTAssertFalse(engine.supportsUnflaggedCorrection(of: "bak", to: "back", score: -5))
        XCTAssertFalse(engine.supportsUnflaggedCorrection(of: "bak", to: "lake", score: -1))
        XCTAssertFalse(engine.supportsCorrection(of: "lamington", to: "leamington", suggested: true, score: -27))
        XCTAssertFalse(engine.supportsCorrection(of: "mor", to: "with", suggested: true, score: -3, capitalized: true))
    }

    func testSpellingEvidenceUsesChangedLettersAcrossDifferentWords() {
        let missingLetter = SpellingEngine.channelEvidence(from: "stret", to: "street")
        XCTAssertGreaterThan(missingLetter, 0)
        XCTAssertEqual(missingLetter, SpellingEngine.channelEvidence(from: "slepy", to: "sleepy"))
        XCTAssertEqual(SpellingEngine.channelEvidence(from: "first", to: "second"), 0)
        XCTAssertTrue(SpellingEngine.soundPair("flour", "flower"))
        XCTAssertTrue(SpellingEngine.soundPair("flower", "flour"))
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
