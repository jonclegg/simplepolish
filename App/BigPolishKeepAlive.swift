import AVFoundation
import Foundation

/// Keeps the app running behind other apps after Big Polish is used, so the
/// keyboard can hand it text without switching apps, the way dictation
/// keyboards keep their app alive. iOS keeps an app running while it plays
/// audio; this plays silence, mixed with whatever else is playing. Measured on
/// an iPhone Air (iOS 27.2): an app kept running this way may use the GPU, and
/// Big Polish ran as fast as in front (4.1 s against 3.7 s for 58 words).
///
/// While running it notes a heartbeat in the App Group every second
/// (`AppGroup.BigPolishService`) and takes requests the keyboard posts as a
/// Darwin notification. It stops itself after `idleLimit` without a Big Polish,
/// or if iOS stops its audio and it can't restart it; the keyboard then goes
/// back to opening the app.
@MainActor
final class BigPolishKeepAlive {
    static let idleLimit: Duration = .seconds(30 * 60)

    /// Called when the keyboard asks for a Big Polish.
    var onRequest: (() -> Void)?

    private(set) var isRunning = false
    private var engine: AVAudioEngine?
    private var heartbeat: Timer?
    private var idleDeadline = ContinuousClock.now

    init() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let keepAlive = Unmanaged<BigPolishKeepAlive>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in keepAlive.requestArrived() }
            },
            AppGroup.bigPolishRequestNotification as CFString, nil, .deliverImmediately)
    }

    /// Starts keeping the app running, or extends the time it keeps going.
    func start() {
        idleDeadline = .now + Self.idleLimit
        guard !isRunning else { return }
        do {
            try startAudio()
        } catch {
            EventLog.write("big polish keep-alive could not start audio: \(error.localizedDescription)")
            return
        }
        isRunning = true
        AppGroup.BigPolishService.beat()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        EventLog.write("big polish keep-alive started")
        Task { await BigPolishEngine.shared.preload() }
    }

    /// Recording takes over the audio session and turns it off when done; this puts the silence back.
    func resumeAfterRecording() {
        guard isRunning else { return }
        restartAudio()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        heartbeat?.invalidate()
        heartbeat = nil
        engine?.stop()
        engine = nil
        AppGroup.BigPolishService.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Task { await BigPolishEngine.shared.unload() }
        EventLog.write("big polish keep-alive stopped")
    }

    private func requestArrived() {
        guard isRunning else { return }
        idleDeadline = .now + Self.idleLimit
        onRequest?()
    }

    private func tick() {
        guard ContinuousClock.now < idleDeadline else { return stop() }
        if engine?.isRunning != true { restartAudio() }
        if isRunning { AppGroup.BigPolishService.beat() }
    }

    /// A phone call or another app can stop the audio; without it iOS suspends the app.
    private func restartAudio() {
        engine?.stop()
        engine = nil
        do {
            try startAudio()
        } catch {
            EventLog.write("big polish keep-alive lost its audio: \(error.localizedDescription)")
            stop()
        }
    }

    private func startAudio() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, options: .mixWithOthers)
        try session.setActive(true)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate))!
        silence.frameLength = silence.frameCapacity
        try engine.start()
        player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
        player.play()
        self.engine = engine
    }
}
