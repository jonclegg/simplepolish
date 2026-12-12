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

    func testCasingAndContractions() {
        XCTAssertEqual(SpellingEngine.postPolish("eQuill is on Iphone and Github's site."),
                       "eQuill is on iPhone and GitHub's site.")
        XCTAssertEqual(SpellingEngine.restoreMissingApostrophes(in: "Ive met Lee Im and iVe. I dont know."),
                       "I've met Lee Im and iVe. I don't know.")
        XCTAssertEqual(SpellingEngine.restoreMissingApostrophes(in: "If Im late, call me. Maybe Ive forgotten."),
                       "If I'm late, call me. Maybe I've forgotten.")
        XCTAssertEqual(SpellingEngine.postPolish("We sailed to Ios."), "We sailed to Ios.")
    }

    func testParagraphBreakAfterLink() throws {
        let literals = PolishLiterals("Visit https://example.org. Also, call me.")
        let formatted = Paragraphs.split(literals.masked, maximumSentences: 4)
        XCTAssertEqual(try literals.restored(in: formatted), "Visit https://example.org.\n\nAlso, call me.")
    }

    func testLiteralsRoundTripWithoutInterpretingTheirContents() throws {
        let text = "SP0Text 🌱 “defo” `a = b` Jo+news@example.org https://example.org/a-b/dont?x=1&y=2#id"
        let literals = PolishLiterals(text)
        XCTAssertFalse(literals.masked.contains("dont"))
        XCTAssertEqual(try literals.restored(in: "See " + literals.masked), "See " + text)
        XCTAssertThrowsError(try literals.restored(in: "SP0Text"))
        XCTAssertThrowsError(try literals.restored(in: literals.masked + " SP0Text"))
    }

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
        ("We were there. They're going to their school.", ["We were there", "They're going to their school"]),
        ("I just tell the team to go home. It works everytime!", ["I just tell", "every time"]),
        ("She wanted two tickets, not four.", ["two tickets", "not four"]),
        ("You might stay, but you must not drive.", ["might stay", "must not drive"]),
        ("We have a favourite colour and a favourite theatre.", ["favourite colour", "favourite theatre"]),
        ("I dont know if youre ready.", ["I don't know", "you're ready"]),
        ("send “unboxd” to jo+test@example.org", ["“unboxd”", "jo+test@example.org"]),
        ("https://example.org/a-b/zephryn?x=1&y=2", ["https://example.org/a-b/zephryn?x=1&y=2"]),
    ]
}
