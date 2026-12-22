import XCTest
@testable import SimplePolish

/// The keyboard types a recording on its own, once, unless it's from an earlier visit.
final class PendingTranscriptTests: XCTestCase {
    override func tearDown() {
        _ = AppGroup.PendingTranscript.take()
    }

    func testARecordingIsTakenOnce() {
        AppGroup.PendingTranscript.set("hello")
        XCTAssertEqual(AppGroup.PendingTranscript.take(), "hello")
        XCTAssertNil(AppGroup.PendingTranscript.take())
    }

    func testAnOldRecordingIsDropped() {
        AppGroup.PendingTranscript.set("hello", recordedAt: Date().addingTimeInterval(-6 * 60))
        XCTAssertNil(AppGroup.PendingTranscript.take())
    }
}
