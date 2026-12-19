import Observation
import UIKit

/// What the keyboard's buttons do. Record hands off to the app, which records
/// and sends back what it heard; the keyboard cleans that up and types it.
/// Polish cleans up the whole text box. Undo takes back whichever last changed
/// the text. Cleanup runs here, on the GPU, because iOS refuses GPU work from
/// an app in the background and the app is in the background by then.
@MainActor
@Observable
final class KeyboardModel {
    enum Notice: Equatable {
        case working(String)
        /// A short confirmation that clears itself, such as "Polished".
        case done(String)
        case message(String)
    }

    /// Which button's work is running, so that button can show it.
    enum Job {
        case record, polish, bigPolish
    }

    /// The last change this keyboard made, so Undo can take it back.
    private struct Change {
        let historyID: UUID
        /// What the change removed: the text box's old text (Polish), or nothing (Record).
        let removed: String
        /// The text this change left just before the cursor.
        let written: String
    }

    private(set) var notice: Notice?
    private(set) var job: Job?
    /// A recording made from another text box is waiting for the person to choose to type it here.
    private(set) var hasWaitingRecording = false
    /// The app has the Big Polish model, so the keyboard offers it.
    private(set) var offersBigPolish = false
    private var lastChange: Change?
    var isWorking: Bool {
        if case .working = notice { return true }
        return false
    }
    var canUndo: Bool { lastChange != nil && !isWorking }

    /// Weak: iOS can free the keyboard's screen while a cleanup is still
    /// running, and the cleanup must then stop, not reach for a freed screen.
    @ObservationIgnored private weak var controller: KeyboardViewController?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The Record or Polish whose result the keyboard shows; one that was given up on doesn't.
    @ObservationIgnored private var currentRun: UUID?
    /// Set once a run starts changing the text, after which the time limit no
    /// longer stops it: stopping then would leave the text half changed.
    @ObservationIgnored private var isTyping = false
    /// Set by a run that finished differently from its usual confirmation, such as Big Polish opening the app.
    @ObservationIgnored private var doneOverride: String?

    /// When the running Record or Polish is given up on. Polish moves it once it knows how long the text is.
    @ObservationIgnored private var deadline = ContinuousClock.now

    /// A short SimplePolish 120M cleanup takes well under a second on an iPhone;
    /// past this, something is wrong. Long text is cleaned in pieces, so budget
    /// scales with length and line count.
    private static func timeLimit(forCharacters count: Int, lines: Int = 1) -> Duration {
        .seconds(60) + .seconds(count / 25) + .seconds(max(0, lines - 1) * 2)
    }
    private static let fullAccessMessage = "Turn on Allow Full Access for SimplePolish in Settings > General > Keyboard > Keyboards."

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    func keyboardWillAppear() {
        guard let controller else { return }
        if controller.hasFullAccess { AppGroup.KeyboardCheckIn.record() }
        offersBigPolish = controller.hasFullAccess && AppGroup.BigPolishInstalled.value
        // Loading the model takes ~5 s; the app starts now, while the person types.
        if offersBigPolish, AppGroup.BigPolishService.isRunning {
            AppGroup.postDarwinNotification(AppGroup.bigPolishWarmUpNotification)
        }
    }

    /// The keyboard is going away: another keyboard may edit the text meanwhile,
    /// so a change is only undoable until then, and work still running must not
    /// change text in whatever field the keyboard shows up in next.
    func keyboardWillDisappear() {
        work?.cancel()
        work = nil
        lastChange = nil
        if isWorking { notice = nil }
    }

    func nextKeyboard() {
        controller?.advanceToNextInputMode()
    }

    // MARK: - Record

    func record() {
        guard let controller else { return }
        guard controller.hasFullAccess else { return notice = .message(Self.fullAccessMessage) }
        guard !isWorking else { return }
        if let document = controller.textDocumentProxy.safeDocumentIdentifier {
            AppGroup.PendingTranscript.noteDocument(document)
        }
        EventLog.write("keyboard record tapped")
        notice = controller.openContainingApp(AppGroup.recordURL)
            ? nil
            : .message("Couldn't open SimplePolish. Open it from the Home Screen to record.")
    }

    /// Types what the app heard, if a recording is waiting: right away when
    /// it's fresh or this is the text box Record was tapped in; otherwise only
    /// when asked, through Type what you said, so an old recording never lands
    /// somewhere unexpected.
    func checkForRecording() {
        guard let controller, controller.isShowing, controller.hasFullAccess, !isWorking else { return }
        if checkForBigPolish() { return }
        guard let document = controller.textDocumentProxy.safeDocumentIdentifier else { return }
        guard let pending = AppGroup.PendingTranscript.peek(for: document) else {
            hasWaitingRecording = false
            return
        }
        if pending.typesItself {
            typeRecording()
        } else if !hasWaitingRecording {
            EventLog.write("keyboard holding an older recording for Type what you said")
            hasWaitingRecording = true
        }
    }

    /// Cleans up and types the waiting recording here.
    func typeRecording() {
        guard let controller, controller.isShowing, controller.hasFullAccess, !isWorking,
              let document = controller.textDocumentProxy.safeDocumentIdentifier,
              let pending = AppGroup.PendingTranscript.peek(for: document)
        else { return }
        let transcript = pending.text
        AppGroup.PendingTranscript.clear()
        hasWaitingRecording = false
        EventLog.write("keyboard got transcript chars=\(transcript.count)")
        let proxy = controller.textDocumentProxy
        run("Cleaning up what you said…", job: .record, done: "Added what you said",
            timeLimit: Self.timeLimit(forCharacters: transcript.count)) { [self] in
            let cleaned: String
            do {
                cleaned = try await CleanupModel.clean(transcript, layout: .makeParagraphs)
                try checkStillShowing()
                guard proxy.safeDocumentIdentifier == document else { throw DocumentReaderError.textChanged }
            } catch CleanupModel.Failure.empty {
                throw RecordError.onlyFiller
            } catch {
                // Nothing was typed, so keep what was said for Type what you said.
                AppGroup.PendingTranscript.putBack(transcript, recordedAt: pending.date)
                throw error
            }
            // Spaces so what was said never runs into the words around the cursor.
            let before = proxy.documentContextBeforeInput ?? ""
            let after = proxy.documentContextAfterInput ?? ""
            let spaceBefore = before.last.map { !$0.isWhitespace } ?? false
            let spaceAfter = after.first.map { !$0.isWhitespace && !$0.isPunctuation } ?? false
            let inserted = (spaceBefore ? " " : "") + cleaned + (spaceAfter ? " " : "")
            let entry = History.Entry(id: UUID(), date: Date(), kind: .record, before: transcript, after: cleaned)
            History.add(entry)
            isTyping = true
            try await Self.typeOut(inserted, into: proxy, document: document)
            lastChange = Change(historyID: entry.id, removed: "", written: inserted)
        }
    }

    // MARK: - Polish

    func polish() {
        guard let controller else { return }
        guard controller.hasFullAccess else { return notice = .message(Self.fullAccessMessage) }
        guard !isWorking else { return }
        let proxy = controller.textDocumentProxy
        guard let document = proxy.safeDocumentIdentifier else {
            notice = .message("Tap the text box and try Polish again.")
            return
        }
        run("Reading your text…", job: .polish, done: "Polished", timeLimit: Self.timeLimit(forCharacters: 0)) { [self] in
            let reader = DocumentReader(proxy: proxy)
            let started = Date()
            let text = try await reader.readWholeDocument()
            EventLog.write(String(format: "keyboard read chars=%d in %.2fs", text.count, Date().timeIntervalSince(started)))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PolishError.nothingToPolish
            }
            let nonEmptyLines = CleanupModel.blocks(of: text)
                .filter { !$0.isBreak && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                .count
            deadline = .now + Self.timeLimit(forCharacters: text.count, lines: max(1, nonEmptyLines))
            notice = .working("Polishing…")
            let polished = try await CleanupModel.clean(text, layout: .keepTheWriters)
            // Replacing deletes backward from the cursor, so it must still be the field that was read.
            try checkStillShowing()
            guard proxy.safeDocumentIdentifier == document else {
                EventLog.write("keyboard text changed: another text box")
                throw DocumentReaderError.textChanged
            }
            // Saved before deleting, so the old text is in History whatever happens next.
            let entry = History.Entry(id: UUID(), date: Date(), kind: .polish, before: text, after: polished)
            History.add(entry)
            isTyping = true
            // The reader left the cursor at the end of the field.
            try await reader.deleteWhatWasRead(text)
            try await Self.typeOut(polished, into: proxy, document: document)
            lastChange = Change(historyID: entry.id, removed: text, written: polished)
        }
    }

    // MARK: - Big Polish

    /// Reads the whole text box and hands it to the app, which runs the big
    /// model. When the app is already running behind this one, the keyboard
    /// waits and swaps the result in right here; otherwise it opens the app, and
    /// swaps the result in when the person comes back.
    func bigPolish() {
        guard let controller else { return }
        guard controller.hasFullAccess else { return notice = .message(Self.fullAccessMessage) }
        guard !isWorking else { return }
        let proxy = controller.textDocumentProxy
        guard let document = proxy.safeDocumentIdentifier else {
            notice = .message("Tap the text box and try Big Polish again.")
            return
        }
        run("Reading your text…", job: .bigPolish, done: "Big Polished", timeLimit: Self.timeLimit(forCharacters: 0)) { [self] in
            let reader = DocumentReader(proxy: proxy)
            let text = try await reader.readWholeDocument()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PolishError.nothingToPolish
            }
            try checkStillShowing()
            let job = AppGroup.BigPolishJob.start(text)
            if AppGroup.BigPolishService.isRunning {
                AppGroup.postDarwinNotification(AppGroup.bigPolishRequestNotification)
                EventLog.write("keyboard big polish asked the running app chars=\(text.count)")
                // Background Big Polish runs on the CPU (~300 characters in
                // 20 seconds on iPhone Air). Allow extra time for slower phones.
                deadline = .now + .seconds(60) + .seconds(text.count / 8)
                notice = .working("Big Polishing…")
                if let finished = try await waitForApp(job) {
                    try await swapIn(finished, reader: reader, read: text, document: document)
                    return
                }
                EventLog.write("keyboard big polish: the running app didn't take it, opening the app")
            }
            EventLog.write("keyboard big polish opening the app chars=\(text.count)")
            doneOverride = "Opening SimplePolish"
            guard controller.openContainingApp(AppGroup.bigPolishURL) else {
                AppGroup.BigPolishJob.clear()
                throw BigPolishError.couldNotOpenApp
            }
        }
    }

    /// Waits for the running app to finish `job`. Returns nil if it hasn't taken
    /// the job within two seconds (iOS may have stopped it), so the caller opens
    /// it. Giving up for any other reason, such as the time limit or the keyboard
    /// closing, takes the job back, so the text isn't changed later after all.
    private func waitForApp(_ job: AppGroup.BigPolishJob.Value) async throws -> AppGroup.BigPolishJob.Value? {
        let takeBy = ContinuousClock.now + .seconds(2)
        do {
            while true {
                try await Task.sleep(for: .milliseconds(100))
                try checkStillShowing()
                guard let current = AppGroup.BigPolishJob.current(), current.id == job.id else {
                    throw BigPolishError.jobLost
                }
                if let failure = current.failure {
                    AppGroup.BigPolishJob.clear()
                    throw BigPolishError.appFailed(failure)
                }
                if current.after != nil {
                    AppGroup.BigPolishJob.clear()
                    return current
                }
                if current.acceptedAt == nil {
                    if ContinuousClock.now > takeBy { return nil }
                } else if !AppGroup.BigPolishService.isRunning {
                    throw BigPolishError.appStopped
                }
            }
        } catch {
            if AppGroup.BigPolishJob.current()?.id == job.id { AppGroup.BigPolishJob.clear() }
            throw error
        }
    }

    /// Replaces the text box's text, just read by `reader` and unchanged since, with the finished job's.
    private func swapIn(_ job: AppGroup.BigPolishJob.Value, reader: DocumentReader, read text: String, document: UUID) async throws {
        guard let after = job.after else { return }
        let entry = History.Entry(id: UUID(), date: Date(), kind: .bigPolish, before: text, after: after)
        History.add(entry)
        try checkStillShowing()
        guard controller?.textDocumentProxy.safeDocumentIdentifier == document else {
            EventLog.write("keyboard big polish not applied: another text box")
            throw BigPolishError.textChanged
        }
        isTyping = true
        try await reader.deleteWhatWasRead(text)
        guard let proxy = controller?.textDocumentProxy else { throw CancellationError() }
        try await Self.typeOut(after, into: proxy, document: document)
        lastChange = Change(historyID: entry.id, removed: text, written: after)
        if job.piecesWithNamesKept > 0 { doneOverride = Self.namesKeptNotice }
    }

    private static let namesKeptNotice = "Big Polished, with regular Polish where a name changed"

    /// Puts a finished Big Polish into the text box, if one is waiting and the
    /// text box still holds exactly what was sent. Returns whether it took this check.
    private func checkForBigPolish() -> Bool {
        guard let job = AppGroup.BigPolishJob.current() else { return false }
        if let failure = job.failure {
            AppGroup.BigPolishJob.clear()
            notice = .message(failure)
            return true
        }
        guard let after = job.after, let controller,
              let document = controller.textDocumentProxy.safeDocumentIdentifier else { return false }
        let proxy = controller.textDocumentProxy
        // Coming back from the app gives the text box a new identifier, so it is
        // recognized by its text: what iOS shows around the cursor must be part of
        // what was sent. Another text box is left alone, and the result waits.
        let visible = (proxy.documentContextBeforeInput ?? "") + (proxy.documentContextAfterInput ?? "")
        guard !visible.isEmpty, job.before.contains(visible) else { return false }
        // Taken once: a swap that fails is not tried again on the next check.
        AppGroup.BigPolishJob.clear()
        let done = job.piecesWithNamesKept == 0 ? "Big Polished" : Self.namesKeptNotice
        run("Putting in Big Polish…", job: .bigPolish, done: done,
            timeLimit: Self.timeLimit(forCharacters: job.before.count)) { [self] in
            let reader = DocumentReader(proxy: proxy)
            let text = try await reader.readWholeDocument()
            try checkStillShowing()
            let entry = History.Entry(id: UUID(), date: Date(), kind: .bigPolish, before: job.before, after: after)
            History.add(entry)
            guard text == job.before, proxy.safeDocumentIdentifier == document else {
                EventLog.write("keyboard big polish not applied: the text changed")
                throw BigPolishError.textChanged
            }
            isTyping = true
            try await reader.deleteWhatWasRead(text)
            try await Self.typeOut(after, into: proxy, document: document)
            lastChange = Change(historyID: entry.id, removed: text, written: after)
        }
        return true
    }

    enum BigPolishError: LocalizedError {
        case couldNotOpenApp, textChanged, jobLost, appStopped
        case appFailed(String)
        var errorDescription: String? {
            switch self {
            case .couldNotOpenApp: "Couldn't open SimplePolish. Open it from the Home Screen and try again."
            case .textChanged: "The text changed, so Big Polish didn't replace it. The result is in SimplePolish's History."
            case .jobLost: "Big Polish lost track of this one. Nothing was changed; try again."
            case .appStopped: AppGroup.BigPolishService.stoppedMessage
            case .appFailed(let message): message
            }
        }
    }

    /// Runs one Record or Polish, showing `status` until it finishes, fails, or runs past the
    /// time limit, then `done` for a moment when it worked.
    private func run(_ status: String, job startedJob: Job, done: String, timeLimit: Duration,
                     _ body: @escaping @MainActor () async throws -> Void) {
        deadline = .now + timeLimit
        doneOverride = nil
        notice = .working(status)
        job = startedJob
        isTyping = false
        let run = UUID()
        currentRun = run
        let task = Task {
            do {
                try await body()
                guard currentRun == run else { return }
                confirm(doneOverride ?? done)
            } catch is CancellationError {
                guard currentRun == run else { return }
                if isWorking { notice = nil }
            } catch {
                EventLog.write("keyboard failed \(error.localizedDescription)")
                guard currentRun == run else { return }
                notice = .message(error.localizedDescription)
            }
            job = nil
            isTyping = false
        }
        work = task
        Task {
            while ContinuousClock.now < deadline, work == task {
                try? await Task.sleep(until: deadline)
            }
            guard !task.isCancelled, work == task, isWorking, !isTyping else { return }
            task.cancel()
            currentRun = nil
            job = nil
            EventLog.write("keyboard gave up at its time limit")
            notice = .message("That took too long, so it stopped. Nothing was changed.")
        }
    }

    /// Shows a short confirmation, then clears it unless something else has replaced it.
    private func confirm(_ text: String) {
        let shown = Notice.done(text)
        notice = shown
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if notice == shown { notice = nil }
        }
    }

    /// Types text in quick pieces, so it flows in rather than appearing in one jump.
    /// At most about 24 pieces, so a long text still takes well under a second.
    /// Not cancellable: stopping halfway would leave half a sentence behind. It
    /// does stop if the person moves to another text box, so the rest never lands there.
    /// Into an empty text box it types everything at once: right after the first
    /// insert into an empty web text area, Safari puts its cursor back at the start
    /// while still showing it after the insert, so the next piece lands ahead of it.
    private static func typeOut(_ text: String, into proxy: UITextDocumentProxy, document: UUID) async throws {
        let empty = (proxy.documentContextBeforeInput ?? "").isEmpty && (proxy.documentContextAfterInput ?? "").isEmpty
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        let wordsPerPiece = empty ? words.count : max(1, (words.count + 23) / 24)
        var pieces: [String] = []
        for start in stride(from: 0, to: words.count, by: wordsPerPiece) {
            let end = min(start + wordsPerPiece, words.count)
            pieces.append(words[start..<end].joined(separator: " ") + (end < words.count ? " " : ""))
        }
        for (index, piece) in pieces.enumerated() {
            guard proxy.safeDocumentIdentifier == document else {
                EventLog.write("keyboard stopped typing: the text box changed after \(index) of \(pieces.count) pieces")
                throw TypingError.textBoxChanged
            }
            proxy.insertText(piece)
            if index < pieces.count - 1 { try? await Task.sleep(for: .milliseconds(30)) }
        }
        if empty { await showCursorAgain(in: proxy) }
    }

    /// After typing into a text box it had emptied, Safari stops showing the
    /// text around the cursor, so the next Polish would find nothing and Undo
    /// couldn't check what it would delete. A move away and back brings it back.
    private static func showCursorAgain(in proxy: UITextDocumentProxy) async {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            guard proxy.documentContextBeforeInput == nil, proxy.documentContextAfterInput == nil else { continue }
            proxy.adjustTextPosition(byCharacterOffset: -1)
            try? await Task.sleep(for: .milliseconds(100))
            proxy.adjustTextPosition(byCharacterOffset: 1)
            return
        }
    }

    /// Stops work whose keyboard was cancelled or freed while the model ran.
    private func checkStillShowing() throws {
        try Task.checkCancellation()
        guard controller != nil else { throw CancellationError() }
    }

    // MARK: - Undo

    func undo() {
        guard let controller, let change = lastChange, !isWorking else { return }
        lastChange = nil
        let proxy = controller.textDocumentProxy
        // The host shares only some of the text before the cursor; what it shares
        // must end the way the change left it, or the cursor has moved or the
        // text was edited since, and deleting would take the wrong characters.
        let before = proxy.documentContextBeforeInput ?? ""
        guard !before.isEmpty, DocumentReader.text(change.written, endsLike: before) || before.hasSuffix(change.written) else {
            notice = .message("The text changed, so there's nothing to undo.")
            return
        }
        for _ in 0..<change.written.count { proxy.deleteBackward() }
        proxy.insertText(change.removed)
        // Undoing a Polish empties the box first; it only moves the cursor if Safari stopped showing it.
        Task { await Self.showCursorAgain(in: proxy) }
        History.markUndone(change.historyID)
        confirm("Put back the way it was")
    }

    enum PolishError: LocalizedError {
        case nothingToPolish
        var errorDescription: String? { "Type some text first, then Polish cleans it up." }
    }

    enum TypingError: LocalizedError {
        case textBoxChanged
        var errorDescription: String? { "You left the text box while it was typing. The full text is in History." }
    }

    enum RecordError: LocalizedError {
        case onlyFiller
        var errorDescription: String? { "Only heard filler words, so there's nothing to type." }
    }
}

extension UITextDocumentProxy {
    /// Reads `documentIdentifier` without Swift's nonnull Objective-C bridge,
    /// which traps (`EXC_BREAKPOINT`) whenever UIKit returns `nil` while the
    /// remote text document interface is attaching or tearing down.
    var safeDocumentIdentifier: UUID? {
        let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard responds(to: selector) else { return nil }
        return perform(selector)?.takeUnretainedValue() as? UUID
    }
}
