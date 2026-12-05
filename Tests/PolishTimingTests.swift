import XCTest
@testable import SimplePolish

/// Times the cleanup model on a typical typed note, printing the log's step times.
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
        try XCTSkipUnless(CleanupModel.isInstalled, "\(CleanupModel.displayName) isn't downloaded on this device")
        let started = Date()
        let cleaned = try await CleanupModel.clean(Self.note, layout: .keepTheWriters)
        let seconds = Date().timeIntervalSince(started)
        let log = (try? String(contentsOf: EventLog.url, encoding: .utf8)) ?? ""
        print("TIMING \(String(format: "%.2f", seconds))s\n\(log.split(separator: "\n").suffix(7).joined(separator: "\n"))\nCLEANED: \(cleaned)")
        XCTAssertLessThan(seconds, 15, "Polish must finish within 15 seconds")
        XCTAssertTrue(cleaned.contains("passport"), cleaned)
    }

    /// About 1,100 words of dictation on eight topics, none repeated: more than the model
    /// takes at once, so it goes through in pieces. Each topic has one word found nowhere
    /// else, which must come out exactly once: missing means a piece was dropped, twice
    /// means the model repeated itself. On the simulator the model runs on the Mac's CPU
    /// and this would take minutes, so it runs on a phone only.
    static let longTopics: [(word: String, text: String)] = [
        ("Wellington", """
            ok so um the first thing is the conference in Wellington, i booked the hotel near the waterfront \
            but i still havent sorted out the airport transfer and like the session i'm presenting at got \
            moved to the second day which honestly is better because i'll have time to rehearse the night before. \
            i also need to print the handouts, maybe thirty copies, and check whether they have a clicker or \
            if i should bring my own because last year the one they gave me kept skipping two slides at a time.
            """),
        ("aquarium", """
            second thing, the kids want to go to the aquarium on saturday and i said yes but i didnt check \
            the hours, i think it opens at nine but closes early on weekends in winter. we should probably \
            pack lunch because the cafe there is super expensive and um the line is always ridiculous around \
            noon. also maya wants to see the octopus feeding which i think is at eleven thirty so we kind of \
            have to get there by eleven at the latest or we'll miss it and she'll be upset the whole day.
            """),
        ("spreadsheet", """
            for work, uh, the budget spreadsheet has a bunch of formulas that broke when someone sorted the \
            columns, so the totals in the summary tab are wrong now. i need to go through each department and \
            re-link the cells, and then send it to finance by thursday. actually maybe wednesday, because they \
            said they want a day to review it before the board meeting, and i'd rather not be the reason \
            everything slips again like it did in march when nobody could find the right version of the file.
            """),
        ("gutters", """
            the house stuff, the gutters on the north side are overflowing every time it rains, i think \
            they're clogged with leaves from the big maple. i could get the ladder out and do it myself but \
            honestly with my back the way it's been i'd rather pay someone, the guy who did the neighbors \
            roof gave them a decent price. also the back door is sticking again, probably the humidity, \
            and the smoke detector in the hallway keeps chirping so it needs a new battery, the nine volt kind.
            """),
        ("marathon", """
            training update, i ran eleven miles on sunday which is the longest so far and my knee felt fine \
            until about mile nine and then it started aching on the outside, so i think it's the IT band thing \
            again. the coach said to foam roll and cut back the mileage this week, so maybe just three easy runs \
            and a swim. the marathon is in eight weeks so there's still time but i don't want to push it and \
            end up injured right before the race like what happened to dan two years ago.
            """),
        ("casserole", """
            dinner plans for the week, monday can be the leftover chili, tuesday i was thinking the chicken \
            casserole my mom makes, i have the recipe somewhere in my email, wednesday is pizza night obviously, \
            and thursday maybe tacos. we're out of rice and onions and we need more olive oil, and um coffee, \
            definitely coffee, the good beans from the place downtown not the supermarket stuff because \
            honestly that stuff tastes burnt no matter how you brew it.
            """),
        ("telescope", """
            for my dad's birthday i was looking at getting him a telescope, he's been talking about the stars \
            ever since that camping trip, and there's one that's not too expensive with a tripod and an app \
            that tells you what you're looking at. but i'm not sure if he'd actually use it or if it would just \
            sit in the garage like the bread maker. maybe i should ask my brother what he thinks, or we could \
            split it and get the nicer model together, which would make it a bigger deal for him.
            """),
        ("dentist", """
            last few things, i need to call the dentist to move my cleaning because it clashes with the \
            parent teacher meeting, and renew the car registration before the end of the month or there's \
            a late fee. oh and reply to sarah about the book club, i haven't even started the book yet so \
            maybe i'll skip this one, it's like six hundred pages. and remind me to back up the laptop \
            because the hard drive has been making a weird clicking noise lately and i really can't lose those photos.
            """),
    ]

    func testLongRecordingIsCleanedInPieces() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Only meaningful on a phone's GPU")
        #else
        try XCTSkipUnless(CleanupModel.isInstalled, "\(CleanupModel.displayName) isn't downloaded on this device")
        let long = Self.longTopics.map(\.text).joined(separator: " ")
        let started = Date()
        let cleaned = try await CleanupModel.clean(long, layout: .makeParagraphs)
        let seconds = Date().timeIntervalSince(started)
        print(String(format: "LONG TIMING %.2fs for %d words in, %d words out", seconds,
                     long.split(whereSeparator: \.isWhitespace).count, cleaned.split(whereSeparator: \.isWhitespace).count))
        print("LONG CLEANED BEGIN\n\(cleaned)\nLONG CLEANED END")
        for topic in Self.longTopics {
            let count = cleaned.lowercased().components(separatedBy: topic.word.lowercased()).count - 1
            XCTAssertEqual(count, 1, "\(topic.word) should come out once")
        }
        #endif
    }
}
