import XCTest
@testable import SimplePolish

/// Links, code and numbers come back from Big Polish exactly as typed, and
/// ordinary corrections are left alone.
final class ProtectedTextTests: XCTestCase {
    private func assertPutBack(_ item: String, changedTo changed: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ProtectedText.restore(from: "i cant open (\(item)), can you chek?", in: "I can't open (\(changed)), can you check?"),
                       "I can't open (\(item)), can you check?", file: file, line: line)
    }

    func testChangedItemsArePutBack() {
        assertPutBack("https://shop.example.com/cataloge?id=7", changedTo: "https://shop.example.com/catalogue?id=7")
        assertPutBack("maria.gonzlez@example.org", changedTo: "maria.gonzalez@example.org")
        assertPutBack("/setings", changedTo: "/settings")
        assertPutBack("feature/add-calender", changedTo: "feature/add-calendar")
        assertPutBack("--forse", changedTo: "--force")
        assertPutBack("max_lenght", changedTo: "max_length")
        assertPutBack("totalAmmount", changedTo: "total amount")
        assertPutBack("fetchAdress()", changedTo: "fetchAddress()")
        assertPutBack("budjet.xlsx", changedTo: "budget.xlsx")
        assertPutBack("@jonny_wrihgt", changedTo: "@jonny_wright")
        assertPutBack("REF-88213", changedTo: "REF-88231")
        assertPutBack("415-555-0188", changedTo: "415-555-0118")
    }

    func testCorrectionsAroundItemsStay() {
        XCTAssertEqual(ProtectedText.restore(from: "Use port 5433 not 5432 plese", in: "Use port 5433, not 5432, please."),
                       "Use port 5433, not 5432, please.")
        XCTAssertEqual(ProtectedText.restore(from: "it cost 1200 at 10:30", in: "It cost 1,200 at 10:30."), "It cost 1,200 at 10:30.")
        for (typed, corrected) in [("we waited late.we left", "We waited late. We left."), ("10 peple", "Ten people"),
                                   ("before/durring/after", "before/during/after"), ("the 1990's", "the 1990s"), ("helLo", "Hello")] {
            XCTAssertEqual(ProtectedText.restore(from: typed, in: corrected), corrected)
        }
    }

    func testAnItemUsedTwiceIsPutBackTwice() {
        XCTAssertEqual(ProtectedText.restore(from: "set user_nmae, then print user_nmae", in: "Set user_name, then print user_name."),
                       "Set user_nmae, then print user_nmae.")
    }

    func testALostItemIsReported() {
        XCTAssertNil(ProtectedText.restore(from: "its at https://example.com/a", in: "It's at the link."))
        XCTAssertNil(ProtectedText.restore(from: "call 415-555-0188 now", in: "Call now."))
    }
}
