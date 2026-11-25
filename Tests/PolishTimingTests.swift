import XCTest
@testable import SimplePolish

/// Times S1-mini on a typical typed note, printing the log's step times.
/// Needs the model already downloaded, so run it after `RecordPipelineTests`
/// or on a phone where the app has finished setting up.
final class PolishTimingTests: XCTestCase {
    static let note = """
        so i was thinking about the trip next month and um i think we should probably book the flights \
        soon because the prices keep going up and like last time we waited too long and it cost us almost \
        twice as much. also we need to figure out where were staying, my sister said she could put us up \
        for a couple nights but i dont want to impose so maybe we get a hotel for the rest of the time. \
        oh and dont forget the dog needs to go to the kennel, i called them yesterday and they said they \
        have room but we need to confirm by friday. can you also check if your passport is still good \
        because i think it expires sometime this year and you know how long renewals take these days. \
        anyway let me know what you think and we can sit down this weekend and plan it all out properly.
        """

    func testPolishIsFast() async throws {
        try XCTSkipUnless(S1Mini.isInstalled, "S1-mini isn't downloaded on this device")
        let started = Date()
        let cleaned = try await S1Mini.clean(Self.note)
        let seconds = Date().timeIntervalSince(started)
        let log = (try? String(contentsOf: EventLog.url, encoding: .utf8)) ?? ""
        print("TIMING \(String(format: "%.2f", seconds))s\n\(log.split(separator: "\n").suffix(7).joined(separator: "\n"))\nCLEANED: \(cleaned)")
        XCTAssertLessThan(seconds, 5, "Polish must finish in about 5 seconds")
        XCTAssertTrue(cleaned.contains("passport"), cleaned)
    }

    /// About 1,400 words, roughly 9 minutes of talking: more than the model takes at once,
    /// so it goes through in pieces. On the simulator the model runs on the Mac's CPU and
    /// this would take minutes, so it runs on a phone only.
    func testLongRecordingIsCleanedInPieces() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Only meaningful on a phone's GPU")
        #else
        try XCTSkipUnless(S1Mini.isInstalled, "S1-mini isn't downloaded on this device")
        let long = Array(repeating: Self.note, count: 9).joined(separator: " ")
        let started = Date()
        let cleaned = try await S1Mini.clean(long)
        let seconds = Date().timeIntervalSince(started)
        print(String(format: "LONG TIMING %.2fs for %d words in, %d words out", seconds,
                     long.split(separator: " ").count, cleaned.split(separator: " ").count))
        XCTAssertGreaterThan(cleaned.split(separator: " ").count, long.split(separator: " ").count / 2,
                             "Most of what was said survives cleanup")
        #endif
    }
}
