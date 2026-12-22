import XCTest
@testable import SimplePolish

/// The guesser must find its place in the source again right after an edit.
/// Tokens here are spelled out: one starting with a space begins a word.
final class AnswerGuesserTests: XCTestCase {
    private static let endOfAnswer: Int32 = -1
    private var vocabulary: [String] = []

    private func token(_ piece: String) -> AnswerGuesser.Token {
        if !vocabulary.contains(piece) { vocabulary.append(piece) }
        return AnswerGuesser.Token(identifier: Int32(vocabulary.firstIndex(of: piece)!),
                                   continuesWord: piece.first!.isLetter)
    }

    private func guess(source: [String], written: [String], count: Int = 3) -> [String] {
        var guesser = AnswerGuesser(source: source.map(token), endOfAnswer: Self.endOfAnswer)
        for piece in written { guesser.wrote(token(piece)) }
        return guesser.guess(count).map { $0 == Self.endOfAnswer ? "END" : vocabulary[Int($0)] }
    }

    func testStartsAtTheStart() {
        XCTAssertEqual(guess(source: ["I", " asked", " Opus", " to"], written: []), ["I", " asked", " Opus"])
    }

    func testContinuesFromCopiedText() {
        XCTAssertEqual(guess(source: ["I", " asked", " Opus", " to"], written: ["I", " asked"]), [" Opus", " to", "END"])
    }

    func testSkipsTheRestOfAReplacedWord() {
        XCTAssertEqual(guess(source: ["I", " will", " re", "ve", "iw", " the", " plan", " today"],
                             written: ["I", " will", " review"]), [" the", " plan", " today"])
    }

    func testStaysPutAfterAnAddedWordOnceTheSourceMatchesAgain() {
        XCTAssertEqual(guess(source: ["I", " went", " to", " store", " with", " Kenji", "."],
                             written: ["I", " went", " to", " the", " store"]), [" with", " Kenji", "."])
    }

    func testMovesPastADroppedWord() {
        XCTAssertEqual(guess(source: ["The", " meeting", " on", " Friday", " it", " should", " move", " soon"],
                             written: ["The", " meeting", " on", " Friday", " should"]), [" move", " soon", "END"])
    }

    func testARepeatedPhraseUsesTheRightCopy() {
        XCTAssertEqual(guess(source: ["to", " the", " dog", ",", " to", " the", " cat"],
                             written: ["to", " the"]), [" dog", ",", " to"])
    }

    func testExpectsTheEndAfterTheSource() {
        XCTAssertEqual(guess(source: ["Thanks", "."], written: ["Thanks", "."]), ["END"])
        XCTAssertEqual(guess(source: [], written: ["Hi"]), ["END"])
    }
}
