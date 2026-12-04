import XCTest
@testable import SimplePolish

final class ParagraphsTests: XCTestCase {
    static let longParagraph = "So I talked to Sarah about the launch today. She thinks we can ship the beta on the 14th if design is done by Friday. The main risk is the payments screen, which still has the bug where the total doesn't update. Engineering says they can fix it but it'll take a couple of days. Also, we need to decide on pricing. I'm leaning toward keeping the free tier but capping it at three projects. Sarah wants to drop it entirely, so we should talk it through. Anyway, can you send me the latest numbers before our call tomorrow?"

    func testBreaksAtTopicChangesAndLongRuns() {
        let result = Paragraphs.split(Self.longParagraph)
        print("PARAGRAPHS:\n\(result)")
        let paragraphs = result.components(separatedBy: "\n\n")
        XCTAssertEqual(paragraphs.count, 4, result)
        XCTAssertTrue(paragraphs[1].hasPrefix("The main risk"), "Four sentences split two and two: \(result)")
        XCTAssertTrue(paragraphs[2].hasPrefix("Also,"), result)
        XCTAssertTrue(paragraphs[3].hasPrefix("Anyway,"), result)
        XCTAssertTrue(paragraphs.allSatisfy { $0.split(separator: ".").count <= 3 + 1 }, result)
    }

    func testNeverChangesTheWords() {
        let result = Paragraphs.split(Self.longParagraph)
        XCTAssertEqual(result.split(whereSeparator: \.isWhitespace), Self.longParagraph.split(whereSeparator: \.isWhitespace))
    }

    func testLeavesShortTextAndListsAlone() {
        XCTAssertEqual(Paragraphs.split("Send the report by Thursday."), "Send the report by Thursday.")
        let list = "Groceries:\n- milk\n- eggs\n- bread"
        XCTAssertEqual(Paragraphs.split(list), list)
    }

    func testKeepsTheModelsOwnParagraphs() {
        let text = "First thought here. Second sentence.\n\nAlso, another topic."
        XCTAssertEqual(Paragraphs.split(text), text)
    }
}

final class PolishBlocksTests: XCTestCase {
    func testBlocksGiveBackTheTextExactly() {
        let text = "First paragraph here.\n\nSecond one.\nA line under it.\n\n\nLast."
        let blocks = S1Mini.blocks(of: text)
        XCTAssertEqual(blocks.map(\.text).joined(), text)
        XCTAssertEqual(blocks.filter { !$0.isBreak }.map(\.text), ["First paragraph here.", "Second one.", "A line under it.", "Last."])
        XCTAssertEqual(blocks.filter(\.isBreak).map(\.text), ["\n\n", "\n", "\n\n\n"])
    }
}

final class DroppedLinesTests: XCTestCase {
    func testAnEmptiedLineLeavesNoBlankLine() {
        XCTAssertEqual(S1Mini.joinDroppingEmptyLines([("Thanks.", false), ("\n", true), ("", false), ("\n", true), ("See you Friday.", false)]),
                       "Thanks.\nSee you Friday.")
        XCTAssertEqual(S1Mini.joinDroppingEmptyLines([("A.", false), ("\n\n", true), ("", false), ("\n", true), ("B.", false)]),
                       "A.\n\nB.")
    }

    func testAnEmptiedFirstOrLastLineLeavesNoStrayBreak() {
        XCTAssertEqual(S1Mini.joinDroppingEmptyLines([("", false), ("\n", true), ("Hello there.", false)]), "Hello there.")
        XCTAssertEqual(S1Mini.joinDroppingEmptyLines([("Hi.", false), ("\n", true), ("", false)]), "Hi.")
    }
}
