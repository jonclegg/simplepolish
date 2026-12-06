import AVFoundation
import Observation
import UIKit

/// Gets the two models onto the phone, then runs Record: microphone, then
/// Parakeet. A recording from the keyboard goes back to the keyboard as heard,
/// and the keyboard cleans it up on the GPU, where iOS lets it run; one made in
/// the app is cleaned here while the app is open.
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
    private(set) var cleanup: ModelState = .waiting
    private(set) var phase: Phase = .idle
    private(set) var history: [History.Entry] = []
    private(set) var keyboardLastSeen: Date?
    private(set) var microphone = AVAudioApplication.shared.recordPermission
    let recorder = Recorder()

    /// App Review (guideline 4.2.3) wants the size shown and a yes before a
    /// first-launch download. A phone that already has both models said yes before.
    private(set) var isDownloadApproved = UserDefaults.standard.bool(forKey: AppModel.downloadApprovedKey)
        || (Transcriber.isDownloaded && CleanupModel.isInstalled)
    static let downloadSize = ByteCountFormatter.string(
        fromByteCount: Int64(Transcriber.byteCount + CleanupModel.byteCount), countStyle: .file)
    private static let downloadApprovedKey = "modelDownloadApproved"

    var isReady: Bool { speech == .ready && cleanup == .ready }
    var isSetUp: Bool { isReady && microphone == .granted && keyboardLastSeen != nil }

    private let transcriber = Transcriber()
    private var isForKeyboard = false
    private var isStartingRecording = false
    private var cleaningTask: Task<Void, Never>?

    // MARK: - Setup

    func approveDownload() {
        UserDefaults.standard.set(true, forKey: Self.downloadApprovedKey)
        isDownloadApproved = true
        prepare()
    }

    /// Downloads and loads whichever model isn't ready. Safe to call each time the app comes to the front.
    func prepare() {
        guard isDownloadApproved else { return }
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
        if cleanup == .waiting || isFailed(cleanup) {
            cleanup = .downloading(0)
            Task {
                do {
                    try await installCleanupModel()
                    cleanup = .ready
                } catch {
                    EventLog.write("cleanup setup failed \(error.localizedDescription)")
                    cleanup = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func isFailed(_ state: ModelState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func installCleanupModel() async throws {
        if CleanupModel.isInstalled {
            CleanupModel.removeSupersededFiles()
            return
        }
        sweepStaleDownloads()
        let started = Date()
        EventLog.write("cleanup download start")
        // Checked under a temporary name, so the keyboard never sees a file that isn't verified.
        let download = CleanupModel.fileURL.deletingLastPathComponent()
            .appendingPathComponent("\(UUID().uuidString).download")
        try await FileDownload.fetch(CleanupModel.remoteURL, expectedBytes: CleanupModel.byteCount, to: download) { bytes in
            Task { @MainActor in
                if case .downloading = self.cleanup { self.cleanup = .downloading(Double(bytes) / Double(CleanupModel.byteCount)) }
            }
        }
        cleanup = .checking
        let digest = try await Task.detached { try CleanupModel.fileSHA256(at: download) }.value
        guard digest == CleanupModel.sha256 else {
            try? FileManager.default.removeItem(at: download)
            throw SetupError.checksum
        }
        if CleanupModel.isInstalled {
            // Another download finished first; keep that one.
            try FileManager.default.removeItem(at: download)
        } else {
            // Clear any truncated or corrupt file at the destination before moving.
            try? FileManager.default.removeItem(at: CleanupModel.fileURL)
            try FileManager.default.moveItem(at: download, to: CleanupModel.fileURL)
        }
        CleanupModel.removeSupersededFiles()
        EventLog.write(String(format: "cleanup download done %.1fs", Date().timeIntervalSince(started)))
    }

    private func sweepStaleDownloads() {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: CleanupModel.directoryURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries where entry.pathExtension == "download" {
            try? FileManager.default.removeItem(at: entry)
        }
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
            phase = .failed(isDownloadApproved
                ? "The speech model is still downloading. Record once setup finishes."
                : "Download the models first: tap Download under Setup.")
            return
        }
        do {
            try await recorder.start()
            phase = .recording
            EventLog.write("record start forKeyboard=\(isForKeyboard)")
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func finishRecording() async {
        guard let audio = recorder.stop() else { return }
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
            return
        }
        phase = .cleaning
        cleaningTask = Task {
            do {
                let cleaned = try await CleanupModel.clean(transcript, layout: .makeParagraphs)
                let entry = History.Entry(id: UUID(), date: Date(), kind: .record, before: transcript, after: cleaned)
                History.add(entry)
                history = History.load()
                phase = .done(entry)
            } catch is CancellationError {
                phase = .failed("Cleanup stopped because the app went to the background. You heard: \(transcript)")
            } catch CleanupModel.Failure.empty {
                phase = .failed(RecordError.onlyFiller.localizedDescription)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// iOS refuses GPU work from an app in the background, so in-app cleanup stops when the app leaves the front.
    func appWillLeaveFront() {
        cleaningTask?.cancel()
        cleaningTask = nil
    }

    // MARK: - History

    func delete(_ entry: History.Entry) {
        History.delete(entry.id)
        history = History.load()
    }

    func deleteAllHistory() {
        History.deleteAll()
        history = []
    }

    enum SetupError: LocalizedError {
        case checksum
        var errorDescription: String? { "The cleanup model didn't download correctly. Try again." }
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
