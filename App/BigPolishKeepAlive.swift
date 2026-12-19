import AVFoundation
import Foundation

/// Keeps the app running behind other apps, so the keyboard can hand Big
/// Polish text without switching apps, the way dictation keyboards keep their
/// app alive. iOS keeps an app running while it plays audio; this plays
/// silence, mixed with whatever else is playing. Measured on an iPhone Air
/// (iOS 27.2): an app kept running this way may use the GPU, and Big Polish
/// ran as fast as in front (4.1 s against 3.7 s for 58 words).
///
/// While running it notes a heartbeat in the App Group every second
/// (`AppGroup.BigPolishService`) and takes two Darwin notifications from the
/// keyboard: a request, and a warm-up as the keyboard appears. It stops after
/// `idleLimit` without a Big Polish, or if iOS stops its audio and it can't
/// restart it; the keyboard then goes back to opening the app.
///
/// One instance lives as long as the app (`AppModel` owns it), which is what
/// makes handing the Darwin center an unretained pointer to it safe.
@MainActor
final class BigPolishKeepAlive {
    static let idleLimit: Duration = .seconds(30 * 60)

    /// The keyboard asked for a Big Polish.
    var onRequest: (() -> Void)?
    /// The keyboard appeared, so a Big Polish may follow.
    var onWarmUp: (() -> Void)?
    /// Keeping the app running ended; work still going would run unprotected.
    var onStop: (() -> Void)?

    private(set) var isRunning = false
    /// Recording owns the audio session meanwhile; the silence isn't restarted.
    private var isPausedForRecording = false
    private var engine: AVAudioEngine?
    private var heartbeat: Timer?
    private var idleDeadline = ContinuousClock.now

    init() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        for name in [AppGroup.bigPolishRequestNotification, AppGroup.bigPolishWarmUpNotification] {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), observer,
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    let keepAlive = Unmanaged<BigPolishKeepAlive>.fromOpaque(observer).takeUnretainedValue()
                    let isRequest = name.rawValue as String == AppGroup.bigPolishRequestNotification
                    Task { @MainActor in keepAlive.notificationArrived(isRequest: isRequest) }
                },
                name as CFString, nil, .deliverImmediately)
        }
    }

    /// Starts keeping the app running, or extends the time it keeps going.
    func start() {
        idleDeadline = .now + Self.idleLimit
        guard !isRunning else { return }
        do {
            if !isPausedForRecording { try startAudio() }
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
    }

    /// Recording switches the audio session to record; the silence must not take
    /// it back meanwhile, whether the keep-alive is running yet or starts during it.
    func pauseForRecording() {
        isPausedForRecording = true
        engine?.stop()
        engine = nil
    }

    /// Recording turns the audio session off when done; this puts the silence back.
    func resumeAfterRecording() {
        isPausedForRecording = false
        guard isRunning else { return }
        idleDeadline = max(idleDeadline, .now + .seconds(60))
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
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            EventLog.write("big polish keep-alive could not turn off audio: \(error.localizedDescription)")
        }
        onStop?()
        Task { await BigPolishEngine.shared.unload() }
        EventLog.write("big polish keep-alive stopped")
    }

    /// Only a request counts as use: the keyboard appearing (a warm-up) doesn't
    /// extend the 30 minutes.
    private func notificationArrived(isRequest: Bool) {
        guard isRunning else { return }
        if isRequest {
            idleDeadline = .now + Self.idleLimit
            onRequest?()
        } else {
            onWarmUp?()
        }
    }

    private func tick() {
        // Stopping mid-recording would turn the audio session off under the microphone.
        guard isPausedForRecording || ContinuousClock.now < idleDeadline else { return stop() }
        if !isPausedForRecording, engine?.isRunning != true { restartAudio() }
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
