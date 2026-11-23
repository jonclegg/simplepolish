import AVFoundation
import Observation

/// Records the microphone to a 16 kHz mono WAV, the format Parakeet reads without resampling.
@MainActor
@Observable
final class Recorder {
    private(set) var elapsed: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    enum Failure: LocalizedError {
        case noPermission

        var errorDescription: String? {
            "SimplePolish can't use the microphone. Turn it on in Settings > Privacy & Security > Microphone."
        }
    }

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.noPermission }
        // Activating the session takes ~200 ms; off the main thread so the button responds at once.
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        }.value

        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        recorder.record()
        self.recorder = recorder
        elapsed = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder else { return }
                self.elapsed = recorder.currentTime
            }
        }
    }

    /// Stops and returns the recording's file.
    func stop() -> URL? {
        timer?.invalidate()
        timer = nil
        guard let recorder else { return nil }
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return recorder.url
    }
}
