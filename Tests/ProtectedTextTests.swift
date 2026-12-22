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
        assertPutBack("getUesrID", changedTo: "getUserID")
        assertPutBack("exmaple.co.uk", changedTo: "example.co.uk")
        assertPutBack("$12.50", changedTo: "$1250")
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

    func testGoodAnswersAreLeftAlone() {
        for (typed, corrected) in [
            ("it was good -i think", "It was good, I think."), ("we left --it was late", "We left. It was late."),
            ("we tried -v an it broke", "We tried it and I broke it."), ("he was late .he said sorry", "He was late. He said sorry."),
            ("meet @noon", "Meet at noon."), ("we ate dinnerThen left", "We ate dinner. Then left."),
            ("i use whatsApp and payPal", "I use WhatsApp and PayPal."), ("use --force --force", "Use --force."),
            ("call 4155550188 now", "Call (415) 555-0188 now."), ("call 415 555 0188 now", "Call 415-555-0188 now."),
            ("its $10.00 at 10:00", "It's $10 at 10."), ("1000 things", "A thousand things."), ("at 10:30 am", "At 10:30am."),
            ("ports 5433 5432", "Ports 5433 and 5432."),
            ("train at 6.17 am", "Train at 6:17 am."), ("on 24th August 2017", "On August 24, 2017."), ("look for 0ct 2002", "Look for Oct 2002."),
            ("call 5551234555 now", "Call 555 1234 555 now."), ("long routes - 500-700 km", "Long routes—500–700 km."),
        ] {
            XCTAssertEqual(ProtectedText.restore(from: typed, in: corrected), corrected)
        }
    }

    func testTheRightOneOfTwoAlikeIsPutBack() {
        XCTAssertEqual(ProtectedText.restore(from: "it should be --no-verify not --no-verfy", in: "It should be --no-verify, not --no-verify."),
                       "It should be --no-verify, not --no-verfy.")
        XCTAssertEqual(ProtectedText.restore(from: "open budget.xlsx not budjet.xlsx", in: "Open budget.xlsx, not budget.xlsx."),
                       "Open budget.xlsx, not budjet.xlsx.")
        XCTAssertEqual(ProtectedText.restore(from: "call (415) 555-0188 now", in: "Call (415) 555-0118 now."), "Call (415) 555-0188 now.")
    }

    func testAnItemUsedTwiceIsPutBackTwice() {
        XCTAssertEqual(ProtectedText.restore(from: "set user_nmae, then print user_nmae", in: "Set user_name, then print user_name."),
                       "Set user_nmae, then print user_nmae.")
    }

    func testALostItemIsReported() {
        XCTAssertNil(ProtectedText.restore(from: "its at https://example.com/a", in: "It's at the link."))
        XCTAssertNil(ProtectedText.restore(from: "call 415-555-0188 now", in: "Call now."))
        XCTAssertNil(ProtectedText.restore(from: "a 500-page-long bok", in: "A 500-page book."))
        XCTAssertNil(ProtectedText.restore(from: "$500 for 500 peple", in: "$500 for people."))
    }
}
