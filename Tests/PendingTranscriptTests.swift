import XCTest
@testable import SimplePolish

/// When the keyboard types a recording on its own, and when it waits to be asked.
final class PendingTranscriptTests: XCTestCase {
    private let recordedIn = UUID()
    private let elsewhere = UUID()

    override func setUp() {
        AppGroup.PendingTranscript.noteDocument(recordedIn)
    }

    override func tearDown() {
        AppGroup.PendingTranscript.clear()
    }

    func testFreshRecordingTypesItselfAnywhere() {
        AppGroup.PendingTranscript.set("hello")
        XCTAssertEqual(AppGroup.PendingTranscript.peek(for: elsewhere)?.typesItself, true)
    }

    func testOlderRecordingWaitsToBeAskedInAnotherTextBox() {
        AppGroup.PendingTranscript.set("hello", recordedAt: Date().addingTimeInterval(-3 * 60))
        XCTAssertEqual(AppGroup.PendingTranscript.peek(for: elsewhere)?.typesItself, false)
        XCTAssertEqual(AppGroup.PendingTranscript.peek(for: recordedIn)?.typesItself, true)
    }

    func testOldRecordingIsDropped() {
        AppGroup.PendingTranscript.set("hello", recordedAt: Date().addingTimeInterval(-6 * 60))
        XCTAssertNil(AppGroup.PendingTranscript.peek(for: recordedIn))
        XCTAssertNil(AppGroup.PendingTranscript.peek(for: recordedIn), "An expired recording is removed, not kept")
    }

    func testRecordingPutBackAfterAFailureWaitsToBeAskedEvenWhereItWasRecorded() {
        AppGroup.PendingTranscript.putBack("hello", recordedAt: Date())
        let pending = AppGroup.PendingTranscript.peek(for: recordedIn)
        XCTAssertEqual(pending?.text, "hello")
        XCTAssertEqual(pending?.typesItself, false)
    }
}
