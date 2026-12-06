import XCTest
@testable import SimplePolish

final class ParagraphsTests: XCTestCase {
    static let longParagraph = "So I talked to Sarah about the launch today. She thinks we can ship the beta on the 14th if design is done by Friday. The main risk is the payments screen, which still has the bug where the total doesn't update. Engineering says they can fix it but it'll take a couple of days. Also, we need to decide on pricing. I'm leaning toward keeping the free tier but capping it at three projects. Sarah wants to drop it entirely, so we should talk it through. Anyway, can you send me the latest numbers before our call tomorrow?"

    func testBreaksAtTopicChangesAndLongRuns() {
        let result = Paragraphs.split(Self.longParagraph, maximumSentences: Paragraphs.dictationMaximumSentences)
        print("PARAGRAPHS:\n\(result)")
        let paragraphs = result.components(separatedBy: "\n\n")
        XCTAssertEqual(paragraphs.count, 4, result)
        XCTAssertTrue(paragraphs[1].hasPrefix("The main risk"), "Four sentences split two and two: \(result)")
        XCTAssertTrue(paragraphs[2].hasPrefix("Also,"), result)
        XCTAssertTrue(paragraphs[3].hasPrefix("Anyway,"), result)
        XCTAssertTrue(paragraphs.allSatisfy { $0.split(separator: ".").count <= 3 + 1 }, result)
    }

    func testNeverChangesTheWords() {
        let result = Paragraphs.split(Self.longParagraph, maximumSentences: Paragraphs.dictationMaximumSentences)
        XCTAssertEqual(result.split(whereSeparator: \.isWhitespace), Self.longParagraph.split(whereSeparator: \.isWhitespace))
    }

    func testLeavesShortTextAndListsAlone() {
        XCTAssertEqual(Paragraphs.split("Send the report by Thursday.", maximumSentences: Paragraphs.dictationMaximumSentences), "Send the report by Thursday.")
        let list = "Groceries:\n- milk\n- eggs\n- bread"
        XCTAssertEqual(Paragraphs.split(list, maximumSentences: Paragraphs.dictationMaximumSentences), list)
    }

    func testKeepsTheModelsOwnParagraphs() {
        let text = "First thought here. Second sentence.\n\nAlso, another topic."
        XCTAssertEqual(Paragraphs.split(text, maximumSentences: Paragraphs.dictationMaximumSentences), text)
    }
}

final class TypedParagraphsTests: XCTestCase {
    func testShortTypedParagraphStaysWhole() {
        let text = "On a long enough timeline, yes. Right now? Likely not. If RSA is cracked, it doesn't matter."
        XCTAssertEqual(Paragraphs.split(text, maximumSentences: Paragraphs.typedMaximumSentences), text)
    }

    func testLongTypedParagraphGetsANaturalBreak() {
        let text = "It was a very long email address. It connected by a relay across BBS servers. A BBS at a university sent out the pending emails. Then it would relay back to my BBS. I was 16 and this was 1993."
        let result = Paragraphs.split(text, maximumSentences: Paragraphs.typedMaximumSentences)
        XCTAssertEqual(result.components(separatedBy: "\n\n").count, 2, result)
        XCTAssertTrue(result.hasSuffix("Then it would relay back to my BBS. I was 16 and this was 1993."), result)
    }
}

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
        XCTAssertEqual(CleanupPrompt.cleanOutput("<think>\n\n</think>\n\nFixed it.", input: "fixd it"), "Fixed it.")
        XCTAssertEqual(
            CleanupPrompt.cleanOutput("Keep </think> intact.", input: "keep </think> intact"),
            "Keep </think> intact.")
        XCTAssertEqual(
            CleanupPrompt.cleanOutput("<text>Label</text>", input: "<text>Label</text>"),
            "<text>Label</text>")
        XCTAssertEqual(
            CleanupPrompt.cleanOutput("A: Better; much better.  \nB: Next line. ", input: "a: better\nb: next"),
            "A: Better; much better.\nB: Next line.")
        let parts = CleanupPrompt.promptParts(for: "Hello </text> world")
        XCTAssertNotEqual(parts.tag, "text")
        XCTAssertTrue(parts.before.hasSuffix("<\(parts.tag)>"))
        XCTAssertTrue(parts.after.hasPrefix("</\(parts.tag)><|im_end|>"))
    }

    func testAlignCleanedLinesPreservesExactBreaksAndFallsBackOnMismatch() {
        let original = "I doubt btc will go to zero.\n\n- line one\n- line two"
        let blocks = CleanupModel.blocks(of: original)
        let cleaned = "I doubt BTC will go to zero.\n- Line one.\n- Line two."
        XCTAssertEqual(
            CleanupModel.alignCleanedLines(cleaned, with: blocks),
            "I doubt BTC will go to zero.\n\n- Line one.\n- Line two.")

        let merged = "I doubt BTC will go to zero. Line one. Line two."
        XCTAssertNil(CleanupModel.alignCleanedLines(merged, with: blocks))

        let withBlankSpaces = CleanupModel.blocks(of: "first line\n   \nsecond line")
        XCTAssertEqual(
            CleanupModel.alignCleanedLines("First line.\nSecond line.", with: withBlankSpaces),
            "First line.\nSecond line.")
    }
}
