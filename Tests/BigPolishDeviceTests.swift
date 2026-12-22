#if !targetEnvironment(simulator)
import UIKit
import XCTest
import os
@testable import SimplePolish

/// Runs Big Polish on an iPhone: downloads the model if it isn't there yet
/// (5 GB, so allow minutes), then times a short message, a paragraph and a
/// long note, and checks names come through unchanged. llama.cpp has no
/// Simulator library, so this runs on a phone only.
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

    /// Exercise the real app notification and model switch independently of
    /// the keyboard host's animation and the short-lived completion notice.
    @MainActor
    func testRepeatRequestWhileBackgrounded() async throws {
        try XCTSkipUnless(BigPolish.isInstalled, "Requires the downloaded Big Polish model")
        try XCTSkipUnless(AppGroup.BigPolishJob.current() == nil, "A keyboard request is pending")
        let sample = Self.samples[0]
        let first = try await BigPolishEngine.shared.polish(sample.text)
        XCTAssertTrue(first.text.contains("review"))
        let settings = try XCTUnwrap(URL(string: UIApplication.openSettingsURLString))
        let opened = await UIApplication.shared.open(settings)
        XCTAssertTrue(opened)
        for _ in 0..<50 where UIApplication.shared.applicationState != .background {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard UIApplication.shared.applicationState == .background else {
            return XCTFail("SimplePolish stayed in front")
        }
        let job = AppGroup.BigPolishJob.start(first.text)
        defer {
            if AppGroup.BigPolishJob.current()?.id == job.id { AppGroup.BigPolishJob.clear() }
        }
        AppGroup.postDarwinNotification(AppGroup.bigPolishRequestNotification)
        let deadline = ContinuousClock.now + AppGroup.BigPolishJob.backgroundTimeLimit(forCharacters: first.text.count)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            let current = try XCTUnwrap(AppGroup.BigPolishJob.current())
            guard current.id == job.id else { return XCTFail("Keyboard job changed") }
            if let failure = current.failure { return XCTFail(failure) }
            if let result = current.after {
                XCTAssertEqual(UIApplication.shared.applicationState, .background)
                XCTAssertNotNil(current.acceptedAt)
                XCTAssertTrue(result.contains("review"))
                for name in sample.mustKeep { XCTAssertTrue(result.contains(name)) }
                return
            }
        }
        XCTFail("Background Big Polish timed out")
    }

    func testBigPolishOnPhone() async throws {
        try XCTSkipUnless(BigPolish.isAvailable, "Big Polish needs an iPhone")
        print("BIGPOLISH memory available to the app before loading: \(os_proc_available_memory() / 1_048_576) MiB")
        do {
            if !BigPolish.isInstalled {
                let started = Date()
                try await BigPolish.download { _ in }
                print("BIGPOLISH \(BigPolish.modelName) download \(String(format: "%.0f", Date().timeIntervalSince(started)))s")
            }
            // The first run maps the weights in from storage; time it apart from the rest.
            let warmStart = Date()
            _ = try await BigPolishEngine.shared.polish("Thanks, see you tomorow.")
            print("BIGPOLISH \(BigPolish.modelName) memory left after loading: \(os_proc_available_memory() / 1_048_576) MiB")
            print("BIGPOLISH \(BigPolish.modelName) first run (load) \(String(format: "%.2f", Date().timeIntervalSince(warmStart)))s")
            // The CPU is what keyboard requests behind another app use.
            for (processor, sample) in [BigPolishEngine.Processor.gpu, .cpu].flatMap({ processor in Self.samples.map { (processor, $0) } }) {
                if sample.name == Self.samples[0].name {
                    _ = try await BigPolishEngine.shared.polish("Thanks, see you tomorow.", processor: processor)
                }
                let started = Date()
                let polished = try await BigPolishEngine.shared.polish(sample.text, processor: processor).text
                let seconds = Date().timeIntervalSince(started)
                let timings = await BigPolishEngine.shared.lastTimings
                print("BIGPOLISH \(BigPolish.modelName) \(processor) \(sample.name) words=\(sample.text.split(separator: " ").count) \(String(format: "%.2f", seconds))s (\(timings))\nOUT: \(polished)")
                for name in sample.mustKeep {
                    XCTAssertTrue(polished.contains(name), "\(BigPolish.modelName) changed \(name): \(polished)")
                }
            }
            // Leaving the app frees the model; that must not crash.
            await BigPolishEngine.shared.unload()
        }
    }
}
#endif
