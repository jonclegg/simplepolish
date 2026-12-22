import AVFoundation
import Observation
import UIKit

/// Gets the models ready, then runs Record (microphone, then Parakeet) and
/// Polish. A recording from the keyboard goes back to the keyboard as heard, and
/// the keyboard asks for it to be polished like any other text; one made in the
/// app is polished here while the app is open.
@MainActor
@Observable
final class AppModel {
    enum ModelState: Equatable {
        case waiting
        case downloading(Double)
        case checking
        case preparing
        case ready
        case failed(String)
    }

    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case cleaning
        /// The keyboard has the transcript and will type it once the person goes back.
        case sentToKeyboard(String)
        case done(History.Entry)
        case failed(String)
    }

    private(set) var speech: ModelState = .waiting
    private(set) var phase: Phase = .idle
    private(set) var polishModel: ModelState = .waiting
    private(set) var bigPolish: BigPolishPhase = .idle
    private(set) var history: [History.Entry] = []
    private(set) var keyboardLastSeen: Date?
    private(set) var microphone = AVAudioApplication.shared.recordPermission
    let recorder = Recorder()

    var isReady: Bool { speech == .ready && polishModel == .ready }
    var isSetUp: Bool { isReady && microphone == .granted && keyboardLastSeen != nil }

    private let transcriber = Transcriber()
    private var isForKeyboard = false
    private var isStartingRecording = false
    private var cleaningTask: Task<Void, Never>?
    private var bigPolishTask: Task<Void, Never>?
    /// The job the keyboard opened the app for, whose progress shows on screen.
    private var jobShown: UUID?
    /// Keeps the app running behind other apps once the Polish model is here,
    /// so the keyboard's Polish happens in place. Lives as long as the app.
    private let keepAlive = BigPolishKeepAlive()

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-testHistoryEditor") {
            let sample = "We was going to the store yesterday."
            History.add(History.Entry(id: UUID(), date: Date(), kind: .polish, before: sample, after: sample))
        }
        #endif
        keepAlive.onRequest = { [weak self] in self?.runWaitingKeyboardJob() }
        keepAlive.onWarmUp = {
            let processor = Self.usableProcessor
            Task { await BigPolishEngine.shared.preload(for: processor) }
        }
        keepAlive.onStop = { [weak self] in self?.keepAliveStopped() }
    }

    /// Where a Polish the keyboard asked for is.
    enum BigPolishPhase: Equatable {
        case idle
        case working(before: String)
        /// The keyboard swaps the text in once the person goes back.
        case sentToKeyboard(before: String, result: BigPolishEngine.Result)
        case failed(String)
    }

    // MARK: - Setup

    /// Downloads and loads whichever model isn't ready. Safe to call each time the app comes to the front.
    func prepare() {
        if speech == .waiting || isFailed(speech) {
            speech = .downloading(0)
            Task {
                do {
                    try await transcriber.prepare { stage in
                        Task { @MainActor in
                            switch stage {
                            case .downloading(let fraction): self.speech = .downloading(fraction)
                            case .preparing: self.speech = .preparing
                            }
                        }
                    }
                    speech = .ready
                } catch {
                    EventLog.write("speech setup failed \(error.localizedDescription)")
                    speech = .failed(error.localizedDescription)
                }
            }
        }
        preparePolish()
    }

    private func preparePolish() {
        guard BigPolish.isAvailable, BigPolish.isInstalled else {
            let reason: BigPolish.Failure = BigPolish.isAvailable ? .notInstalled : .unavailable
            polishModel = .failed(reason.localizedDescription)
            return
        }
        guard polishModel != .ready else { return }
        polishModel = .ready
        do {
            try BigPolish.removeEarlierModels()
        } catch {
            EventLog.write("could not remove earlier models: \(error.localizedDescription)")
        }
    }

    private func isFailed(_ state: ModelState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    func requestMicrophone() async {
        _ = await AVAudioApplication.requestRecordPermission()
        microphone = AVAudioApplication.shared.recordPermission
        EventLog.write("microphone \(microphone == .granted ? "allowed" : "refused")")
    }

    /// Picks up what the keyboard did while the app was away, and permission changed in Settings.
    func refresh() {
        microphone = AVAudioApplication.shared.recordPermission
        history = History.load()
        keyboardLastSeen = AppGroup.KeyboardCheckIn.lastSeen
        if BigPolish.isInstalled { keepAlive.start() }
    }

    // MARK: - Record

    /// The keyboard's Record button opened the app. Recording starts at once,
    /// even while the speech model is still loading; it's needed only at Stop.
    func recordForKeyboard() async {
        guard phase != .recording, phase != .transcribing, phase != .cleaning else { return }
        isForKeyboard = true
        await startRecording()
    }

    /// The big button in the app.
    func toggleRecording() async {
        switch phase {
        case .recording:
            await finishRecording()
        case .transcribing, .cleaning:
            return
        case .idle, .sentToKeyboard, .done, .failed:
            isForKeyboard = false
            await startRecording()
        }
    }

    private func startRecording() async {
        // Starting takes ~200 ms; a second tap or link in that time is the same request.
        guard !isStartingRecording else { return }
        isStartingRecording = true
        defer { isStartingRecording = false }
        guard Transcriber.isDownloaded else {
            phase = .failed("The speech model is still downloading. Record once setup finishes.")
            return
        }
        keepAlive.pauseForRecording()
        do {
            try await recorder.start()
            phase = .recording
            EventLog.write("record start forKeyboard=\(isForKeyboard)")
        } catch {
            keepAlive.resumeAfterRecording()
            phase = .failed(error.localizedDescription)
        }
    }

    private func finishRecording() async {
        guard let audio = recorder.stop() else { return }
        keepAlive.resumeAfterRecording()
        EventLog.write(String(format: "record stop %.1fs", recorder.elapsed))
        phase = .transcribing
        // People leave for the keyboard right after Stop; transcription runs on
        // the Neural Engine, which iOS allows in the background.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask {
            // Ending it here lets iOS suspend the app rather than kill it; transcription
            // carries on when the app is opened again. The log shows why the keyboard waited.
            EventLog.write("record background time ran out while transcribing")
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        defer { if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) } }
        defer { try? FileManager.default.removeItem(at: audio) }
        let transcript: String
        do {
            transcript = try await transcriber.transcribe(audio)
            guard !transcript.isEmpty else { throw RecordError.heardNothing }
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        if isForKeyboard {
            AppGroup.PendingTranscript.set(transcript)
            phase = .sentToKeyboard(transcript)
            // The keyboard asks for the polish as soon as the person goes back.
            Task { await BigPolishEngine.shared.preload(for: .cpu) }
            return
        }
        phase = .cleaning
        cleaningTask = Task {
            do {
                guard !Fillers.isPureFiller(transcript) else { throw RecordError.onlyFiller }
                let cleaned = try await BigPolishEngine.shared.polishDictation(transcript).text
                let entry = History.Entry(id: UUID(), date: Date(), kind: .record, before: transcript, after: cleaned)
                History.add(entry)
                history = History.load()
                phase = .done(entry)
            } catch is CancellationError {
                phase = .failed("Cleanup stopped because the app went to the background. You heard: \(transcript)")
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Stop in-app cleanup when the app leaves the front. The audio session
    /// lets us keep serving keyboard requests on the CPU in the background.
    func appWillLeaveFront() {
        cleaningTask?.cancel()
        cleaningTask = nil
        guard !keepAlive.isRunning else { return }
        if let bigPolishTask {
            bigPolishTask.cancel()
            self.bigPolishTask = nil
            if case .working = bigPolish, var job = AppGroup.BigPolishJob.current(), job.after == nil {
                job.failure = "Polish stopped because you left SimplePolish before it finished. Nothing was changed."
                AppGroup.BigPolishJob.save(job)
            }
            bigPolish = .idle
        }
        Task { await BigPolishEngine.shared.unload() }
    }

    // MARK: - Polish

    /// The keyboard's Polish button opened the app with the text box's text waiting.
    func bigPolishForKeyboard() {
        jobShown = AppGroup.BigPolishJob.current()?.id
        runWaitingKeyboardJob()
    }

    /// iOS refuses GPU work behind another app. Opened by the keyboard's link,
    /// the app is still launching (inactive), not yet active, and may use it.
    private static var usableProcessor: BigPolishEngine.Processor {
        UIApplication.shared.applicationState == .background ? .cpu : .gpu
    }

    /// Runs the job the keyboard left, if one is waiting and nothing else is
    /// running; otherwise it is picked up when the running one ends. If the
    /// keyboard opened the app for it, progress shows on screen and the keyboard
    /// puts the result in when the person goes back; otherwise it waits in place.
    private func runWaitingKeyboardJob() {
        guard bigPolishTask == nil else { return }
        guard var job = AppGroup.BigPolishJob.current(), job.acceptedAt == nil,
              job.after == nil, job.failure == nil else { return }
        let showing = job.id == jobShown
        let processor = Self.usableProcessor
        job.acceptedAt = Date()
        guard BigPolish.isInstalled else {
            job.failure = BigPolish.Failure.notInstalled.localizedDescription
            AppGroup.BigPolishJob.save(job)
            if showing { bigPolish = .failed(BigPolish.Failure.notInstalled.localizedDescription) }
            return
        }
        AppGroup.BigPolishJob.save(job)
        keepAlive.start()
        EventLog.write("big polish for keyboard chars=\(job.before.count) inPlace=\(!showing)")
        if showing { bigPolish = .working(before: job.before) }
        bigPolishTask = Task {
            do {
                let result = job.isDictation
                    ? try await BigPolishEngine.shared.polishDictation(job.before, processor: processor)
                    : try await BigPolishEngine.shared.polish(job.before, processor: processor)
                try Task.checkCancellation()
                job.after = result.text
                job.partsLeftAsTyped = result.partsLeftAsTyped
                saveIfStillWaiting(job)
                if showing { bigPolish = .sentToKeyboard(before: job.before, result: result) }
            } catch {
                // Leaving the app or the keep-alive stopping cancels the run, and says so.
                guard !Task.isCancelled else { return }
                job.failure = error.localizedDescription
                saveIfStillWaiting(job)
                if showing { bigPolish = .failed(error.localizedDescription) }
            }
            bigPolishTask = nil
            runWaitingKeyboardJob()
        }
        watchForAbandonment(of: job.id)
    }

    /// A keyboard that gives up takes its job back; the run for it then stops,
    /// so a retry right after isn't kept waiting behind it.
    private func watchForAbandonment(of id: UUID) {
        guard let running = bigPolishTask else { return }
        Task {
            while bigPolishTask == running {
                try? await Task.sleep(for: .milliseconds(300))
                guard bigPolishTask == running, AppGroup.BigPolishJob.current()?.id != id else { continue }
                EventLog.write("big polish job abandoned by the keyboard, stopping it")
                running.cancel()
                bigPolishTask = nil
                if case .working = bigPolish { bigPolish = .idle }
                runWaitingKeyboardJob()
                return
            }
        }
    }

    /// Saves a finished job only if the keyboard is still waiting for that one:
    /// it may have given up, or left a newer job, which must not be overwritten.
    /// A result nobody is waiting for goes to History.
    private func saveIfStillWaiting(_ job: AppGroup.BigPolishJob.Value) {
        guard AppGroup.BigPolishJob.current()?.id == job.id else {
            EventLog.write("big polish result for a job the keyboard no longer waits for")
            if let after = job.after {
                History.add(History.Entry(id: UUID(), date: Date(), kind: job.isDictation ? .record : .polish, before: job.before, after: after))
                history = History.load()
            }
            return
        }
        AppGroup.BigPolishJob.save(job)
    }

    /// Without the keep-alive, iOS may stop the app at any moment, so a run in
    /// the background ends now and the keyboard is told.
    private func keepAliveStopped() {
        guard UIApplication.shared.applicationState != .active, let bigPolishTask else { return }
        bigPolishTask.cancel()
        self.bigPolishTask = nil
        if var job = AppGroup.BigPolishJob.current(), job.acceptedAt != nil, job.after == nil {
            job.failure = AppGroup.BigPolishService.stoppedMessage
            AppGroup.BigPolishJob.save(job)
        }
        if case .working = bigPolish { bigPolish = .failed(AppGroup.BigPolishService.stoppedMessage) }
    }

    func dismissBigPolish() {
        bigPolish = .idle
    }

    // MARK: - History

    func save(_ text: String, for entry: History.Entry) -> Bool {
        History.edit(entry.id, text: text)
        history = History.load()
        return history.first { $0.id == entry.id }?.after == text
    }

    func delete(_ entry: History.Entry) {
        History.delete(entry.id)
        history = History.load()
    }

    func deleteAllHistory() {
        History.deleteAll()
        history = []
    }

    enum RecordError: LocalizedError {
        case heardNothing
        case onlyFiller

        var errorDescription: String? {
            switch self {
            case .heardNothing: "Didn't hear anything. Try again."
            case .onlyFiller: "Only heard filler words, so there's nothing to type."
            }
        }
    }
}
