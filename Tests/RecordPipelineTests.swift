import XCTest
@testable import SimplePolish

/// Runs Record's whole pipeline on a spoken clip (made with macOS `say`):
/// Parakeet, then S1-mini. Downloads the models on the first run (about 1 GB).
final class RecordPipelineTests: XCTestCase {
    func testSpokenClipComesOutClean() async throws {
        let model = await AppModel()
        await model.prepare()
        for _ in 0..<1200 where await model.setup != .ready {
            if case .failed(let message) = await model.setup { XCTFail(message); return }
            try await Task.sleep(for: .seconds(1))
        }
        let ready = await model.setup
        XCTAssertEqual(ready, .ready)

        let clip = Bundle(for: Self.self).url(forResource: "hello", withExtension: "wav")!
        let transcriber = Transcriber()
        try await transcriber.prepare { _ in }
        let transcript = try await transcriber.transcribe(clip)
        print("transcript: \(transcript)")
        XCTAssertTrue(transcript.lowercased().contains("budget"), transcript)

        let started = Date()
        let cleaned = try await S1Mini.clean(transcript, onGPU: false)
        print("cleaned in \(Date().timeIntervalSince(started))s: \(cleaned)")
        XCTAssertTrue(cleaned.lowercased().contains("budget"), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" um "), cleaned)
        XCTAssertFalse(cleaned.lowercased().contains(" uh "), cleaned)
    }
}
