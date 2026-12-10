import XCTest
@testable import SimplePolish

/// Runs Record's whole pipeline on a spoken clip (made with macOS `say`):
/// Parakeet, then the cleanup model. Downloads the models on the first run (about 600 MB).
final class RecordPipelineTests: XCTestCase {
    func testSpokenClipComesOutClean() async throws {
        // The app hosting this test downloads the models when it launches.
        for _ in 0..<1200 where !(CleanupModel.isInstalled && Transcriber.isDownloaded) {
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertTrue(CleanupModel.isInstalled && Transcriber.isDownloaded, "Models didn't download in 20 minutes")

        let clip = Bundle(for: Self.self).url(forResource: "hello", withExtension: "wav")!
        let transcriber = Transcriber()
        try await transcriber.prepare { _ in }
        let transcript = try await transcriber.transcribe(clip)
        print("transcript: \(transcript)")
        XCTAssertTrue(transcript.lowercased().contains("budget"), transcript)

        let started = Date()
        let cleaned = try await CleanupModel.clean(transcript, layout: .makeParagraphs)
        print("cleaned in \(Date().timeIntervalSince(started))s: \(cleaned)")
        XCTAssertTrue(cleaned.lowercased().contains("budget"), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" um "), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" uh "), cleaned)
    }
}
