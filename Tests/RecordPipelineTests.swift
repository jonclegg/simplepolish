import XCTest
@testable import SimplePolish

/// Runs Record's whole pipeline on a spoken clip (made with macOS `say`):
/// Parakeet, then Polish. The app downloads the speech model on the first run
/// (about 480 MB); the Polish model must already be on the phone.
final class RecordPipelineTests: XCTestCase {
    func testSpokenClipComesOutClean() async throws {
        try XCTSkipUnless(BigPolish.isAvailable && BigPolish.isInstalled, "The Polish model isn't on this device")
        // The app hosting this test downloads the speech model when it launches.
        for _ in 0..<1200 where !Transcriber.isDownloaded {
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertTrue(Transcriber.isDownloaded, "The speech model didn't download in 20 minutes")

        let clip = Bundle(for: Self.self).url(forResource: "hello", withExtension: "wav")!
        let transcriber = Transcriber()
        try await transcriber.prepare { _ in }
        let transcript = try await transcriber.transcribe(clip)
        print("transcript: \(transcript)")
        XCTAssertTrue(transcript.lowercased().contains("budget"), transcript)

        let started = Date()
        let cleaned = try await BigPolishEngine.shared.polishDictation(transcript).text
        print("cleaned in \(Date().timeIntervalSince(started))s: \(cleaned)")
        XCTAssertTrue(cleaned.lowercased().contains("budget"), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" um "), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" uh "), cleaned)
    }
}
