import XCTest
@testable import SimplePolish

/// Runs Big Polish on an iPhone: downloads the model if it isn't there yet
/// (several gigabytes, so allow minutes), then times a short message, a
/// paragraph and a long note, and checks names come through unchanged.
/// llama.cpp has no Simulator library, so this runs on a phone only.
final class BigPolishDeviceTests: XCTestCase {
    static let samples: [(name: String, text: String, mustKeep: [String])] = [
        ("message", "I asked Opus to reveiw the pull request but it hasnt got back to me yet, can you check with Siobhan?",
         ["Opus", "Siobhan"]),
        ("paragraph", """
            Me and Kenji was thinking that the meeting on thursday it should be moved because alot of people \
            from the team is going to be at the Figma conference, and also the room we booked it is to small \
            for everyone. Can we maybe do it next week instead, or what do you think is best for everybody?
            """, ["Kenji", "Figma"]),
        ("note", """
            so i was thinking about the trip next month and i think we should probably book the flights soon \
            because the prices keep going up and last time we waited to long and it cost us almost twice as much. \
            also we need to figure out where were staying, my sister said she could put us up for a couple nights \
            but i dont want to impose so maybe we get an Airbnb for the rest of the time. oh and dont forget the \
            dog needs to go to the kennel, i called them yesterday and they said they have room but we need to \
            confirm by friday. can you also check if your passport is still good because i think it expires \
            sometime this year and you know how long renewals take these days.
            """, ["Airbnb"]),
    ]

    func testBigPolishOnPhone() async throws {
        try XCTSkipUnless(BigPolish.isAvailable, "Big Polish needs an iPhone")
        if !BigPolish.isInstalled {
            let started = Date()
            try await BigPolish.download { _ in }
            print("BIGPOLISH download \(String(format: "%.0f", Date().timeIntervalSince(started)))s")
        }
        // The first run maps the weights in from storage; time it apart from the rest.
        let warmStart = Date()
        _ = try await BigPolishEngine.shared.polish("Thanks, see you tomorow.")
        print("BIGPOLISH first run (load) \(String(format: "%.2f", Date().timeIntervalSince(warmStart)))s")
        for sample in Self.samples {
            let started = Date()
            let polished = try await BigPolishEngine.shared.polish(sample.text)
            let seconds = Date().timeIntervalSince(started)
            print("BIGPOLISH \(sample.name) words=\(sample.text.split(separator: " ").count) \(String(format: "%.2f", seconds))s\nIN: \(sample.text)\nOUT: \(polished)")
            for name in sample.mustKeep {
                XCTAssertTrue(polished.contains(name), "\(name) was changed: \(polished)")
            }
        }
        let log = (try? String(contentsOf: EventLog.url, encoding: .utf8)) ?? ""
        print("BIGPOLISH log\n" + log.split(separator: "\n").filter { $0.contains("big polish") }.suffix(16).joined(separator: "\n"))
    }
}
