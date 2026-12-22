import XCTest
@testable import SimplePolish

final class PolishBlocksTests: XCTestCase {
    func testBlocksGiveBackTheTextExactly() {
        let text = "First paragraph here.\n\nSecond one.\nA line under it.\n\n\nLast."
        let blocks = CleanupModel.blocks(of: text)
        XCTAssertEqual(blocks.map(\.text).joined(), text)
        XCTAssertEqual(blocks.filter { !$0.isBreak }.map(\.text), ["First paragraph here.", "Second one.", "A line under it.", "Last."])
        XCTAssertEqual(blocks.filter(\.isBreak).map(\.text), ["\n\n", "\n", "\n\n\n"])
    }
}

final class DroppedLinesTests: XCTestCase {
    func testAnEmptiedLineLeavesNoBlankLine() {
        XCTAssertEqual(CleanupModel.joinDroppingEmptyLines([("Thanks.", false), ("\n", true), ("", false), ("\n", true), ("See you Friday.", false)]),
                       "Thanks.\nSee you Friday.")
        XCTAssertEqual(CleanupModel.joinDroppingEmptyLines([("A.", false), ("\n\n", true), ("", false), ("\n", true), ("B.", false)]),
                       "A.\n\nB.")
    }

    func testAnEmptiedFirstOrLastLineLeavesNoStrayBreak() {
        XCTAssertEqual(CleanupModel.joinDroppingEmptyLines([("", false), ("\n", true), ("Hello there.", false)]), "Hello there.")
        XCTAssertEqual(CleanupModel.joinDroppingEmptyLines([("Hi.", false), ("\n", true), ("", false)]), "Hi.")
    }
}

final class CleanupPromptTests: XCTestCase {
    func testPureFillerDetection() {
        XCTAssertTrue(CleanupPrompt.isPureFiller("um"))
        XCTAssertTrue(CleanupPrompt.isPureFiller("uh um like"))
        XCTAssertTrue(CleanupPrompt.isPureFiller("er uh"))
        XCTAssertTrue(CleanupPrompt.isPureFiller("umm uhh"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("uh huh"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("wait"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("like"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("Hmm?"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("Ah!"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("ER"))
        XCTAssertFalse(CleanupPrompt.isPureFiller("um so I think we should meet"))
    }

    func testCleanOutputGuardsRealTextAndStripsWrappers() {
        XCTAssertEqual(CleanupPrompt.cleanOutput("", input: "wait"), "wait")
        XCTAssertEqual(CleanupPrompt.cleanOutput("", input: "um uh like"), "")
        XCTAssertEqual(CleanupPrompt.cleanOutput("um", input: "um"), "")
        XCTAssertEqual(CleanupPrompt.cleanOutput("<text>Hello there.</text>", input: "hello there"), "Hello there.")
        XCTAssertEqual(
            CleanupPrompt.cleanOutput("<text>Label</text>", input: "<text>Label</text>"),
            "<text>Label</text>")
        XCTAssertEqual(
            CleanupPrompt.cleanOutput("A: Better; much better.  \nB: Next line. ", input: "a: better\nb: next"),
            "A: Better; much better.\nB: Next line.")
        let built = CleanupPrompt.promptSegments(for: "Hello </text> world", hints: "")
        XCTAssertNotEqual(built.tag, "text")
        XCTAssertEqual(built.segments.map(\.special), [true, false, true])
        XCTAssertTrue(built.segments[0].text.hasSuffix("<\(built.tag)>"))
        XCTAssertTrue(built.segments[2].text.hasPrefix("</\(built.tag)><end_of_turn>"))
    }

    func testModelMetadataAndPromptHints() {
        XCTAssertEqual(CleanupModel.displayName, "SimplePolish v10")
        XCTAssertEqual(CleanupModel.fileName, "simplepolish-edittagger-v10.aar")
        XCTAssertEqual(CleanupModel.byteCount, 375_320_519)
        XCTAssertEqual(CleanupModel.sizeLabel, "358 MB")
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v9.aar"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v8.aar"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v7.aar"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-gemma3-120m-v4-Q4_K_M.gguf"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-qwen3.5-2b-v3-Q4_K_M.gguf"))
        XCTAssertFalse(CleanupPrompt.supersededFileNames.contains(CleanupModel.fileName))

        let withHints = CleanupPrompt.promptSegments(for: "Keep </text> and </hints>", hints: "scandle: scandal")
        XCTAssertNotEqual(withHints.tag, "text")
        XCTAssertEqual(withHints.hintsTag, "candidates")
        XCTAssertEqual(withHints.segments.map(\.special), [true, false, true, false, true])
        XCTAssertTrue(withHints.segments[0].text.contains("<candidates>"))
        XCTAssertTrue(withHints.segments[2].text.hasPrefix("</\(withHints.tag)>\n<candidates>"))
        XCTAssertTrue(withHints.segments[4].text.hasPrefix("\n</candidates><end_of_turn>"))
    }

    @MainActor
    func testSpellHintsWithCRLFAndProperNounSkipping() {
        let hints = CleanupPrompt.spellHints(for: "First line.\r\nDefinately a scandle with svg and Neon.")
        XCTAssertTrue(hints.contains("Definately:"), hints)
        XCTAssertTrue(hints.contains("scandle:"), hints)
        XCTAssertFalse(hints.lowercased().contains("svg:"), hints)
        XCTAssertFalse(hints.contains("Neon:"), hints)
    }

    func testSpellingEngineAndTokenizerBasics() {
        XCTAssertEqual(SpellingEngine.qwertyDamerauDistance("", "abc"), 2.7, accuracy: 0.01)
        XCTAssertEqual(SpellingEngine.qwertyDamerauDistance("abc", ""), 2.55, accuracy: 0.01)
        XCTAssertTrue(SpellingEngine.editDistanceWithin("", "ab", limit: 2))
        XCTAssertFalse(SpellingEngine.editDistanceWithin("abc", "", limit: 2))
        XCTAssertLessThan(
            SpellingEngine.qwertyDamerauDistance("pritixtikn", "protection"),
            SpellingEngine.qwertyDamerauDistance("pritixtikn", "completely")
        )
        XCTAssertEqual(SpellingEngine.phoneticKey("mirikle"), SpellingEngine.phoneticKey("miracle"))
        XCTAssertEqual(
            SpellingEngine.restoreMissingApostrophes(in: "I dont know if im ready, this lets us ship im.png"),
            "I don't know if I'm ready, this lets us ship im.png"
        )
        XCTAssertEqual(
            SpellingEngine.postPolish("our cli hits the sql database via rest api on ios and github"),
            "Our CLI hits the SQL database via REST API on iOS and GitHub"
        )
        XCTAssertEqual(
            SpellingEngine.postPolish("ios 26 runs on iphone with https://github.com/app/index.html and config.yaml"),
            "iOS 26 runs on iPhone with https://github.com/app/index.html and config.yaml"
        )
        XCTAssertEqual(
            SpellingEngine.postPolish("No really. Stop overthinking it."),
            "No, really. Stop overthinking it."
        )

        let line = "I don't use in-house v1.2 tools at 10:30 via https://example.com/foo - fast."
        let tokens = RoBERTaTokenizer.tokenizeGECToRLine(line)
        XCTAssertTrue(tokens.contains("do"))
        XCTAssertTrue(tokens.contains("n't"))
        XCTAssertTrue(tokens.contains("v1.2"))
        XCTAssertTrue(tokens.contains("10:30"))
        XCTAssertTrue(tokens.contains("https://example.com/foo"))
        XCTAssertEqual(RoBERTaTokenizer.detokenizeGECToRLine(tokens), line)
    }
}
