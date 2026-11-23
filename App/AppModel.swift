import Observation
import UIKit

/// Gets the two models onto the phone, then runs Record: microphone, Parakeet,
/// S1-mini, and the result handed to the keyboard through the App Group.
@MainActor
@Observable
final class AppModel {
    enum Setup: Equatable {
        case notStarted
        case downloading
        case ready
        case failed(String)
    }

    enum Phase: Equatable {
        case idle
        case recording
        case working
        case done(String)
        case failed(String)
    }

    private(set) var setup: Setup = .notStarted
    private(set) var speechProgress = 0.0
    private(set) var cleanupProgress = 0.0
    private(set) var phase: Phase = .idle
    /// Whether this recording came from the keyboard, so its text goes back there.
    private(set) var isForKeyboard = false
    let recorder = Recorder()

    private let transcriber = Transcriber()
    private var startsRecordingWhenReady = false

    /// Downloads and loads both models, once. Safe to call each time the app comes to the front.
    func prepare() {
        switch setup {
        case .downloading, .ready: return
        case .notStarted, .failed: break
        }
        setup = .downloading
        Task {
            do {
                async let speech: Void = transcriber.prepare { fraction in
                    Task { @MainActor in self.speechProgress = fraction }
                }
                async let cleanup: Void = installCleanupModel()
                _ = try await (speech, cleanup)
                setup = .ready
                if startsRecordingWhenReady {
                    startsRecordingWhenReady = false
                    await startRecording()
                }
            } catch {
                setup = .failed(error.localizedDescription)
            }
        }
    }

    private func installCleanupModel() async throws {
        if S1Mini.isInstalled {
            cleanupProgress = 1
            return
        }
        try await FileDownload.fetch(S1Mini.remoteURL, expectedBytes: S1Mini.byteCount, to: S1Mini.fileURL) { bytes in
            Task { @MainActor in self.cleanupProgress = Double(bytes) / Double(S1Mini.byteCount) }
        }
        let digest = try await Task.detached { try S1Mini.fileSHA256(at: S1Mini.fileURL) }.value
        guard digest == S1Mini.sha256 else {
            try? FileManager.default.removeItem(at: S1Mini.fileURL)
            throw SetupError.checksum
        }
        cleanupProgress = 1
    }

    /// The keyboard's Record button opened the app.
    func recordForKeyboard() async {
        isForKeyboard = true
        guard phase != .recording, phase != .working else { return }
        guard setup == .ready else {
            startsRecordingWhenReady = true
            prepare()
            return
        }
        await startRecording()
    }

    /// The big button in the app.
    func toggleRecording() async {
        switch phase {
        case .recording:
            await finishRecording()
        case .working:
            return
        case .idle, .done, .failed:
            isForKeyboard = false
            await startRecording()
        }
    }

    private func startRecording() async {
        do {
            phase = .recording
            try await recorder.start()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func finishRecording() async {
        guard let audio = recorder.stop() else { return }
        phase = .working
        // People leave for the keyboard right after Stop; finish anyway.
        let backgroundTask = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
        defer { try? FileManager.default.removeItem(at: audio) }
        do {
            let transcript = try await transcriber.transcribe(audio)
            guard !transcript.isEmpty else { throw RecordError.heardNothing }
            let cleaned: String
            do {
                cleaned = try await S1Mini.clean(transcript, onGPU: false)
            } catch S1Mini.Failure.empty {
                throw RecordError.onlyFiller
            }
            if isForKeyboard { AppGroup.PendingText.set(cleaned) }
            phase = .done(cleaned)
        } catch {
            phase = .failed(error.localizedDescription)
        }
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
