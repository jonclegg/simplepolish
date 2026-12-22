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

final class FillersTests: XCTestCase {
    func testPureFillerDetection() {
        XCTAssertTrue(Fillers.isPureFiller("um"))
        XCTAssertTrue(Fillers.isPureFiller("uh um like"))
        XCTAssertTrue(Fillers.isPureFiller("er uh"))
        XCTAssertTrue(Fillers.isPureFiller("umm uhh"))
        XCTAssertFalse(Fillers.isPureFiller("uh huh"))
        XCTAssertFalse(Fillers.isPureFiller("wait"))
        XCTAssertFalse(Fillers.isPureFiller("like"))
        XCTAssertFalse(Fillers.isPureFiller("Hmm?"))
        XCTAssertFalse(Fillers.isPureFiller("Ah!"))
        XCTAssertFalse(Fillers.isPureFiller("ER"))
        XCTAssertFalse(Fillers.isPureFiller("um so I think we should meet"))
    }
}
