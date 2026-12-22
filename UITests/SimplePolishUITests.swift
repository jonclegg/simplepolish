import XCTest

/// Drives the real app and the real keyboard, the way a person would, from a
/// fresh install. The tests run in name order and build on each other: setup,
/// keyboard, Polish, Record, History. Each step attaches screenshots.
final class SimplePolishUITests: XCTestCase {
    static let messyText = "so um i think we should uh probably move the meeting to thursday because like half the team is out on wednesday and we need everyone there to decide on the budget"

    let app = XCUIApplication(bundleIdentifier: "com.jonclegg.SimplePolish")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    let reminders = XCUIApplication(bundleIdentifier: "com.apple.reminders")

    override func setUp() {
        continueAfterFailure = false
        // System alerts (microphone permission, Full Access) are answered as a person would.
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Allow", "OK", "Continue", "Not Now"] where alert.buttons[label].firstMatch.exists {
                alert.buttons[label].firstMatch.tap()
                return true
            }
            return false
        }
    }

    // MARK: - 1. Setup

    func test1_SetupFinishesFromFreshInstall() {
        app.launch()
        let speechReady = app.descendants(matching: .any)["Speech model Ready"]
        let polishReady = app.descendants(matching: .any)["Polish model Ready"]
        let setupRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'Speech model' OR identifier BEGINSWITH 'Polish model'"))
        let started = Date()
        var lastReport = Date.distantPast
        // The setup card goes away once everything is set up.
        func finished() -> Bool {
            (speechReady.exists && polishReady.exists)
                || (app.buttons["recordButton"].exists && setupRows.count == 0)
        }
        // Downloads plus preparing the speech model for this device; generous, but finite.
        while !finished() {
            XCTAssertLessThan(Date().timeIntervalSince(started), 20 * 60, "Setup didn't finish in 20 minutes")
            if let failure = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Try again'")).firstMatch as XCUIElement?,
               app.buttons["Try again"].exists {
                attach("setup failed")
                XCTFail("Setup failed: \(failure.label)")
            }
            if Date().timeIntervalSince(lastReport) > 30 {
                lastReport = Date()
                let rows = setupRows.allElementsBoundByIndex.map(\.identifier)
                print("SETUP \(Int(Date().timeIntervalSince(started)))s: \(rows)")
                attach("setup at \(Int(Date().timeIntervalSince(started)))s")
            }
            sleep(2)
        }
        print("SETUP finished in \(Int(Date().timeIntervalSince(started)))s")
        attach("setup finished")

        let allow = app.buttons["allowMicrophone"]
        if allow.exists {
            allow.tap()
            // The system's permission prompt belongs to SpringBoard, not the app.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let systemAllow = springboard.alerts.buttons["Allow"].firstMatch
            XCTAssertTrue(systemAllow.waitForExistence(timeout: 10), "No microphone prompt")
            attach("microphone prompt")
            systemAllow.tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["Microphone Allowed"].waitForExistence(timeout: 10) || setupRows.count == 0,
                      "Microphone isn't allowed")
        attach("microphone allowed")
    }

    // MARK: - 2. Keyboard

    func test2_KeyboardTurnsOnInSettings() {
        settings.launch()
        tap("General", in: settings)
        tap("Keyboard", in: settings)
        tap("Keyboards", in: settings)
        if !element("SimplePolish", in: settings).waitForExistence(timeout: 3) {
            tap("Add New Keyboard", in: settings)
            tap("SimplePolish", in: settings)
        }
        tap("SimplePolish", in: settings)
        let fullAccess = settings.switches["Allow Full Access"]
        XCTAssertTrue(fullAccess.waitForExistence(timeout: 10))
        if (fullAccess.value as? String) != "1" {
            fullAccess.switches.firstMatch.exists ? fullAccess.switches.firstMatch.tap() : fullAccess.tap()
            let allow = settings.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        XCTAssertEqual(fullAccess.value as? String, "1", "Allow Full Access didn't turn on")
        attach("full access on")

        // The app shows the keyboard as ready once it has appeared with Full Access.
        app.launch()
        focusTryField(text: "")
        switchToSimplePolish(in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["Keyboard Ready"].waitForExistence(timeout: 10)
                      || !app.descendants(matching: .any)["Keyboard Not set up yet"].exists)
        attach("keyboard ready")
    }

    // MARK: - 3. Polish and Undo

    func test3_PolishCleansTheWholeTextBoxAndUndoRestoresIt() throws {
        try requireBigPolish()
        app.launchArguments = ["-tryText", Self.messyText]
        app.launch()
        let field = focusTryField(text: Self.messyText)
        switchToSimplePolish(in: app)

        let started = Date()
        app.buttons["keyboardPolish"].tap()
        // The polished text flows in over a moment; it's all there once the keyboard says Polished.
        XCTAssertTrue(waitForNotice("Polished", in: app, timeout: 30), "Keyboard shows: \(noticeText(in: app))")
        let seconds = Date().timeIntervalSince(started)
        let polished = field.value as? String ?? ""
        print("POLISH \(String(format: "%.1f", seconds))s: \(polished)")
        attach("polished")
        XCTAssertLessThan(seconds, 25, "Polish took \(seconds)s")
        XCTAssertTrue(polished.first?.isUppercase == true, polished)
        XCTAssertFalse(polished.lowercased().contains(" um "), polished)
        XCTAssertTrue(polished.lowercased().contains("budget"), polished)
        XCTAssertTrue(["", "Polished"].contains(noticeText(in: app)), "Keyboard shows: \(noticeText(in: app))")

        app.buttons["keyboardUndo"].tap()
        let restored = waitForValue(of: field, timeout: 5) { $0 == Self.messyText }
        XCTAssertEqual(restored, Self.messyText)
        attach("undone")

        // Polish again, so History has one undone and one kept.
        app.buttons["keyboardPolish"].tap()
        _ = waitForValue(of: field, timeout: 30) { $0 != Self.messyText }
        attach("polished again")
    }

    // MARK: - 3c. Polish a web text area with two paragraphs

    /// A reply box on a web page, like Hacker News: two paragraphs, a blank
    /// line between them, and the cursor after a trailing space. The page is
    /// served from the Mac by `python3 -m http.server 8765 -d UITests/Pages`.
    func test3c_PolishCleansAWebTextAreaWithTwoParagraphs() throws {
        try requireBigPolish()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        XCUIDevice.shared.system.open(URL(string: "http://localhost:8765/reply.html")!)
        let field = safari.webViews.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20), "No reply box. Is the page server running? python3 -m http.server 8765 -d UITests/Pages")
        field.tap()
        switchToSimplePolish(in: safari)
        waitUntilIdle(safari)
        let original = field.value as? String ?? ""
        attach("before polish")

        safari.buttons["keyboardPolish"].tap()
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, noticeText(in: safari).hasSuffix("…") {
            Thread.sleep(forTimeInterval: 0.25)
        }
        let polished = field.value as? String ?? ""
        print("POLISH web: notice=\(noticeText(in: safari)) text=\(polished.debugDescription)")
        attach("after polish")
        XCTAssertTrue(["", "Polished"].contains(noticeText(in: safari)), "Keyboard shows: \(noticeText(in: safari))")
        XCTAssertNotEqual(polished, original)
        XCTAssertTrue(polished.contains("imagine"), polished)
        XCTAssertTrue(polished.contains("lesser"), polished)
        XCTAssertTrue(polished.hasPrefix("I couldn"), "Words out of order: \(polished)")
        XCTAssertTrue(polished.contains("\n\n"), "Paragraph break lost: \(polished)")
        XCTAssertEqual(polished.components(separatedBy: "disagree").count, 2, "First paragraph doubled or lost: \(polished)")

        safari.buttons["keyboardUndo"].tap()
        let restored = waitForValue(of: field, timeout: 5) { $0 == original }
        print("UNDO web: notice=\(noticeText(in: safari)) text=\(restored.debugDescription)")
        attach("undone")
        XCTAssertEqual(restored, original)

        // Safari still shows the keyboard the text after Undo, so Polish reads it all again.
        safari.buttons["keyboardPolish"].tap()
        let again = Date().addingTimeInterval(90)
        while Date() < again, noticeText(in: safari).hasSuffix("…") {
            Thread.sleep(forTimeInterval: 0.25)
        }
        let polishedAgain = field.value as? String ?? ""
        print("POLISH again web: notice=\(noticeText(in: safari)) text=\(polishedAgain.debugDescription)")
        XCTAssertTrue(["", "Polished"].contains(noticeText(in: safari)), "Keyboard shows: \(noticeText(in: safari))")
        XCTAssertTrue(polishedAgain.hasPrefix("I couldn") && polishedAgain.contains("lesser"), polishedAgain)
    }

    // MARK: - 3b. Switch back to the iOS keyboard

    func test3b_ABCButtonSwitchesToTheOtherKeyboard() {
        app.launch()
        _ = focusTryField(text: "")
        switchToSimplePolish(in: app)
        let abc = app.buttons["keyboardNext"]
        XCTAssertTrue(abc.isHittable, "No ABC button on the keyboard")
        abc.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["keyboardPolish"])
        waitForExpectations(timeout: 5)
        attach("after ABC")
    }

    // MARK: - 3d. Enter

    func test3d_EnterStartsANewLine() {
        app.launchArguments = ["-tryText", "One"]
        app.launch()
        let field = focusTryField(text: "One")
        switchToSimplePolish(in: app)
        // Below the text, so the cursor lands at its end.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        waitUntilIdle(app)
        app.buttons["keyboardEnter"].tap()
        XCTAssertEqual(waitForValue(of: field, timeout: 5) { $0 == "One\n" }, "One\n")
        attach("after enter")
    }

    // MARK: - 4. Record from the keyboard in another app

    func test4_RecordFromKeyboardTypesIntoAnotherApp() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("On a phone this would add a reminder to the owner's real Reminders; test4b covers Record there.")
        #endif
        try requireBigPolish()
        // The app is running before the keyboard opens it, so it keeps this
        // setting: Record hears the bundled clip instead of the room.
        app.launchEnvironment["SIMPLEPOLISH_TEST_AUDIO"] = "hello"
        app.launch()
        reminders.launch()
        dismissWelcome(in: reminders)
        // A first launch shows welcome and iCloud prompts that can swallow the first tap.
        // A new, empty reminder: reminders left by earlier runs have Title fields too.
        let field = reminders.textFields.matching(NSPredicate(format: "label == 'Title' AND (value == nil OR value == '')")).firstMatch
        let saidBefore = reminders.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'budget' OR value CONTAINS[c] 'budget'")).count
        for _ in 0..<3 where !field.exists {
            let add = reminders.buttons["New Reminder"]
            XCTAssertTrue(add.waitForExistence(timeout: 10), "No New Reminder button")
            add.tap()
            dismissWelcome(in: reminders)
            _ = field.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(field.exists, "No Title field in Reminders")
        switchToSimplePolish(in: reminders)
        waitUntilIdle(reminders)

        reminders.buttons["keyboardRecord"].tap()
        // Record opens SimplePolish, which starts recording at once.
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Record didn't open SimplePolish")
        XCTAssertTrue(app.staticTexts["recordingStatus"].waitForExistence(timeout: 10), "Recording didn't start")
        attach("recording")
        sleep(2)
        app.buttons["stopRecording"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sentToKeyboard"].waitForExistence(timeout: 30),
                      "Transcript wasn't sent: \(app.staticTexts["recordError"].exists ? app.staticTexts["recordError"].label : "")")
        attach("sent to keyboard")

        // Going back, as a person taps ◀: the keyboard cleans up and types it.
        reminders.activate()
        XCTAssertTrue(reminders.wait(for: .runningForeground, timeout: 10))
        // Reminders closes an empty reminder when it leaves the front. Then the
        // keyboard holds the recording until it's asked to type it somewhere.
        if !field.waitForExistence(timeout: 5) {
            reminders.buttons["New Reminder"].tap()
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            switchToSimplePolish(in: reminders)
        }
        receiveRecording(in: reminders)
        let said = reminders.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'budget' OR value CONTAINS[c] 'budget'"))
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, said.count <= saidBefore { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertGreaterThan(said.count, saidBefore, "The recording never appeared in Reminders")
        let saidIt = said.element(boundBy: said.count - 1)
        let typed = (saidIt.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? saidIt.label
        print("RECORD typed: \(typed)")
        attach("typed into Reminders")
        XCTAssertTrue(typed.lowercased().contains("budget"), typed)
        XCTAssertFalse(typed.lowercased().contains(" uh "), typed)

    }

    /// Record from the keyboard in the app's own Try box, coming back to the
    /// box later (the transcript waits), then Undo.
    func test4b_RecordWaitsForTheKeyboardAndUndoRemovesIt() throws {
        try requireBigPolish()
        app.launchEnvironment["SIMPLEPOLISH_TEST_AUDIO"] = "hello"
        app.launchArguments = ["-tryText", "Notes:"]
        app.launch()
        let field = focusTryField(text: "Notes:")
        switchToSimplePolish(in: app)
        waitUntilIdle(app)
        app.buttons["keyboardRecord"].tap()
        XCTAssertTrue(app.staticTexts["recordingStatus"].waitForExistence(timeout: 10), "Recording didn't start")
        sleep(2)
        app.buttons["stopRecording"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sentToKeyboard"].waitForExistence(timeout: 30))

        // Below the text, so the cursor lands at its end.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)).tap()
        switchToSimplePolish(in: app)
        receiveRecording(in: app)
        let typed = waitForValue(of: field, timeout: 30) { $0.lowercased().contains("budget") }
        print("RECORD in app typed: \(typed)")
        // Wherever the cursor landed, the recording is set off from "Notes:" by a space.
        XCTAssertTrue(typed.contains("Notes:"), typed)
        XCTAssertTrue(typed.lowercased().contains("budget"), typed)
        XCTAssertFalse(typed.contains(".Notes") || typed.contains(":So"), typed)
        attach("record typed in app")

        XCTAssertTrue(app.buttons["keyboardUndo"].waitForExistence(timeout: 5))
        app.buttons["keyboardUndo"].tap()
        let afterUndo = waitForValue(of: field, timeout: 5) { $0 == "Notes:" }
        XCTAssertEqual(afterUndo, "Notes:")
        attach("record undone")
    }

    // MARK: - 5. History

    func test5_HistoryShowsEveryRecordAndPolish() {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["historyEntry"].firstMatch.waitForExistence(timeout: 10))
        let entries = app.descendants(matching: .any).matching(identifier: "historyEntry").allElementsBoundByIndex.map(\.label)
        print("HISTORY \(entries)")
        attach("history")
        XCTAssertTrue(entries.contains { $0.contains("Polish") && $0.contains("Undone") }, "\(entries)")
        XCTAssertTrue(entries.contains { $0.contains("Polish") && !$0.contains("Undone") }, "\(entries)")
        XCTAssertTrue(entries.contains { $0.contains("Record") }, "\(entries)")

        let copy = app.buttons.matching(identifier: "copyEntry").firstMatch
        copy.tap()
        let copied = expectation(for: NSPredicate(format: "label == 'Copied'"), evaluatedWith: copy)
        wait(for: [copied], timeout: 2)

        app.descendants(matching: .any).matching(identifier: "historyEntry").firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["historyDraft"].waitForExistence(timeout: 5))
        attach("history detail")
    }

    #if targetEnvironment(simulator)
    func testHistoryEditor() {
        app.launchArguments = ["-testHistoryEditor"]
        app.launch()
        let entry = app.buttons.matching(identifier: "historyEntry").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        let copy = app.buttons.matching(identifier: "copyEntry").firstMatch
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")
        entry.tap()
        let draft = app.descendants(matching: .any)["historyDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let draftCopy = app.buttons.matching(identifier: "copyEntry").firstMatch
        draftCopy.tap()
        XCTAssertEqual(draftCopy.label, "Copied")
        draft.tap()
        draft.typeText(" Hello. ")
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(entry.label.contains("Hello"))
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertTrue(entry.label.contains("Hello"))
        entry.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue((draft.value as? String)?.contains("Hello") == true)
        app.buttons["Original"].tap()
        XCTAssertTrue(app.staticTexts["We was going to the store yesterday."].exists)
        app.buttons["Delete"].firstMatch.tap()
        app.buttons.matching(identifier: "Delete").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
    }
    #endif

    // MARK: - Helpers

    @discardableResult
    private func focusTryField(text: String) -> XCUIElement {
        // The Try box is in Settings; Home is the history list.
        let settingsButton = app.navigationBars.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 20), "No Settings button")
        settingsButton.tap()
        let field = app.textViews["tryField"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), "No Try box")
        field.tap()
        return field
    }

    // MARK: - 6. Polish behind another app and through the app

    /// With SimplePolish running behind Safari (opened once, Polish
    /// downloaded), the keyboard's Polish rewrites the text box in place:
    /// SimplePolish never comes to the front, and names like Opus stay. Uses a
    /// page made from a data URL, so nothing is saved anywhere.
    func test6_BigPolishWorksInPlaceWhileTheAppRunsBehind() throws {
        try requireBigPolish()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        let field = openBigPolishPage(in: safari)
        assertBigPolishInPlace(in: safari, field: field)
    }

    private func assertBigPolishInPlace(in safari: XCUIApplication, field: XCUIElement) {
        safari.buttons["keyboardPolish"].tap()
        let deadline = Date().addingTimeInterval(75)
        var sawApp = false
        while Date() < deadline, noticeText(in: safari) != "Polished" {
            if app.state == .runningForeground { sawApp = true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let polished = field.value as? String ?? ""
        print("BIG POLISH in place: notice=\(noticeText(in: safari)) sawApp=\(sawApp) text=\(polished.debugDescription)")
        attach("after polish")
        XCTAssertFalse(sawApp, "Polish switched to SimplePolish instead of working in place")
        XCTAssertEqual(noticeText(in: safari), "Polished")
        XCTAssertTrue(polished.contains("Opus") && polished.contains("Siobhan"), polished)
        XCTAssertTrue(polished.contains("review"), polished)
    }

    /// Opens a blank text box in Safari, types a messy sentence with names into it, and switches to SimplePolish.
    private func openBigPolishPage(in safari: XCUIApplication) -> XCUIElement {
        safari.launch()
        let page = "data:text/html,<meta name=viewport content='width=device-width'><textarea style='width:90vw;height:40vh;font-size:20px'></textarea>"
        // iOS won't open a data URL from outside Safari, so it's typed into the address bar.
        let address = safari.textFields["Address"]
        if !address.waitForExistence(timeout: 5) {
            safari.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Address'")).firstMatch.tap()
        }
        XCTAssertTrue(address.waitForExistence(timeout: 10), "No Safari address bar")
        address.tap()
        address.typeText(page + "\n")
        let field = safari.webViews.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20), "No text box on the data page")
        field.tap()
        let messy = "I asked Opus to reveiw the pull request but it hasnt got back to me yet, can you check with Siobhan?"
        field.typeText(messy)
        switchToSimplePolish(in: safari)
        waitUntilIdle(safari)
        attach("before polish")

        return field
    }

    /// Opens SimplePolish and checks the Polish model is there, which starts it running in the background.
    private func requireBigPolish() throws {
        app.launch()
        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.tap()
        guard app.descendants(matching: .any)["Polish model Ready"].waitForExistence(timeout: 5) else {
            throw XCTSkip("The Polish model isn't on this device")
        }
    }

    /// With SimplePolish not running, Polish opens it, and the keyboard puts the result in on the way back.
    func test6b_BigPolishOpensTheAppWhenItIsNotRunning() throws {
        try requireBigPolish()
        app.terminate()
        // The app's heartbeat must go stale before the keyboard stops trusting it.
        Thread.sleep(forTimeInterval: 4)
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        let field = openBigPolishPage(in: safari)
        safari.buttons["keyboardPolish"].tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Polish didn't open SimplePolish")
        XCTAssertTrue(app.staticTexts["bigPolishDone"].waitForExistence(timeout: 60), "SimplePolish didn't finish")
        attach("app finished")
        safari.activate()
        // Coming back by the test runner, not ◀, can leave the keyboard down.
        if !safari.buttons["keyboardPolish"].waitForExistence(timeout: 3) {
            field.tap()
            switchToSimplePolish(in: safari)
        }
        // Safari can finish animating after the completion notice disappears.
        let polished = waitForValue(of: field, timeout: 30) {
            $0.contains("Opus") && $0.contains("review") && $0.contains("Siobhan")
        }
        attach("after polish via app")
        XCTAssertTrue(polished.contains("Opus") && polished.contains("review") && polished.contains("Siobhan"), polished)

        // Wait for the first confirmation to clear so it can't pass the
        // second assertion. The app last loaded the model for the GPU.
        let clearBy = Date().addingTimeInterval(5)
        while Date() < clearBy, noticeText(in: safari) == "Polished" {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertNotEqual(noticeText(in: safari), "Polished")
        assertBigPolishInPlace(in: safari, field: field)
    }

    /// Taps 🌐 until the SimplePolish keyboard shows.
    private func switchToSimplePolish(in host: XCUIApplication) {
        // A keyboard can take several seconds to draw the first time after a boot.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !host.buttons["keyboardPolish"].exists, !host.buttons["Next keyboard"].exists {
            Thread.sleep(forTimeInterval: 0.5)
        }
        for _ in 0..<6 {
            if host.buttons["keyboardPolish"].exists { return }
            let next = host.buttons["Next keyboard"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 10), "No 🌐 key")
            next.tap()
            if host.buttons["keyboardPolish"].waitForExistence(timeout: 2) { return }
        }
        attach("keyboard never showed")
        XCTFail("Couldn't switch to the SimplePolish keyboard")
    }

    /// Types the waiting recording: on its own in the text box Record was tapped
    /// in, or by tapping Type what you said anywhere else.
    private func receiveRecording(in host: XCUIApplication) {
        let typeIt = host.buttons["typeRecording"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !typeIt.exists, !noticeText(in: host).hasSuffix("…") {
            Thread.sleep(forTimeInterval: 0.25)
        }
        if typeIt.exists {
            print("RECORD offered through Type what you said")
            attach("type what you said")
            typeIt.tap()
        } else {
            print("RECORD typing on its own")
        }
    }

    /// Waits out anything the keyboard is still doing, such as a recording left from an earlier run.
    private func waitUntilIdle(_ host: XCUIApplication) {
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline, noticeText(in: host).hasSuffix("…") {
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func waitForNotice(_ text: String, in host: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if noticeText(in: host) == text { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func noticeText(in host: XCUIApplication) -> String {
        let notice = host.staticTexts["keyboardNotice"]
        return notice.exists ? notice.label.trimmingCharacters(in: .whitespaces) : ""
    }

    private func waitForValue(of field: XCUIElement, timeout: TimeInterval, until done: (String) -> Bool) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var value = ""
        while Date() < deadline {
            value = field.value as? String ?? ""
            if done(value) { return value }
            Thread.sleep(forTimeInterval: 0.25)
        }
        attach("timed out waiting")
        return value
    }

    /// The first cell, button or text whose label starts with `label`, so small
    /// wording changes between iOS versions ("…" or "...") don't matter.
    private func element(_ label: String, in host: XCUIApplication) -> XCUIElement {
        let match = NSPredicate(format: "label BEGINSWITH %@", label)
        for query in [host.cells, host.buttons, host.staticTexts] {
            let found = query.matching(match).firstMatch
            if found.exists { return found }
        }
        return host.cells.matching(match).firstMatch
    }

    private func tap(_ label: String, in host: XCUIApplication) {
        var target = element(label, in: host)
        for _ in 0..<3 where !target.waitForExistence(timeout: 4) {
            host.swipeUp()
            target = element(label, in: host)
        }
        if !target.exists {
            print("SCREEN while looking for \(label):\n\(host.debugDescription)")
            attach("missing \(label)")
        }
        XCTAssertTrue(target.exists, "Couldn't find \(label)")
        target.tap()
    }

    private func dismissWelcome(in host: XCUIApplication) {
        for label in ["Continue", "Not Now"] where host.buttons[label].firstMatch.waitForExistence(timeout: 2) {
            host.buttons[label].firstMatch.tap()
        }
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
