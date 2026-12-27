import AVFoundation
import UIKit

/// The voice level for the animation, read by the view as often as it draws.
final class MicMeter {
    fileprivate(set) var strength = 0.0
}

/// One conversation with the microphone: listening, noticing that you have finished, handing over the recording.
@MainActor
final class Talk: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        /// The recording is on its way to the DJ, or being thought about.
        case working
    }

    @Published private(set) var phase = Phase.idle
    /// You have started to speak.
    @Published private(set) var speaking = false
    /// The listening screen is open: from the first tap until the DJ has something to play or say.
    @Published private(set) var showing = false
    /// Push-to-talk: the button is held down, letting go sends.
    @Published private(set) var holding = false
    /// What the DJ understood, while it is still working.
    @Published var heard: String?

    let meter = MicMeter()

    enum Music { case silent, low, normal }

    /// How loud the music should be: silent while you speak, low while the DJ thinks, then normal again.
    var onMusic: ((Music) -> Void)?
    /// The recording and how long it took.
    var onRecording: ((Data, Double) -> Void)?
    var onProblem: ((String) -> Void)?
    /// Cancelled while the DJ was still working on it.
    var onCancel: (() -> Void)?

    let microphone: Microphone
    private let settings: Settings
    private let tones = Tones()
    private var detector = EndOfSpeech()
    private var timer: Timer?
    private var asking = false

    init(settings: Settings) {
        self.settings = settings
        #if DEBUG
        microphone = AppEnvironment.overrides["CARDJ_FAKE_MIC"] == "1" ? ScriptedMicrophone() : PhoneMicrophone()
        #else
        microphone = PhoneMicrophone()
        #endif
    }

    var isListening: Bool { phase == .listening }

    // MARK: start and end

    func begin() {
        guard phase != .listening, !asking else { return }
        if microphone is PhoneMicrophone, AVAudioSession.sharedInstance().recordPermission != .granted {
            asking = true
            AVAudioSession.sharedInstance().requestRecordPermission { ok in
                Task { @MainActor in
                    self.asking = false
                    if ok {
                        self.begin()
                    } else {
                        self.onProblem?("Car DJ may not use the microphone. Allow it in the iPhone's Settings, under Car DJ.")
                    }
                }
            }
            return
        }
        // the microphone hears the car's speakers: silence first
        onMusic?(.silent)
        do {
            try microphone.start()
        } catch {
            onMusic?(.normal)
            failed()            // to be heard, too: this may have been the steering wheel
            onProblem?(error.localizedDescription)
            return
        }
        Haptics.listen(settings)
        if settings.sounds { tones.play(.listen) }
        switch settings.pause {
        case .short: detector = EndOfSpeech(.short)
        case .normal: detector = EndOfSpeech(.normal)
        case .long: detector = EndOfSpeech(.long)
        }
        heard = nil
        speaking = false
        phase = .listening
        showing = true
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard phase == .listening else { return }
        let state = detector.feed(microphone.level(), at: microphone.time)
        meter.strength = detector.strength
        if speaking != (state == .speaking) { speaking = state == .speaking }
        if microphone.time >= detector.rule.limit { return finish() }
        guard settings.autoStop && !holding else { return }
        switch state {
        case .finished: finish()
        case .silence: cancel(because: "I didn't hear anything.")
        default: break
        }
    }

    /// Send what was said so far.
    func finish() {
        guard phase == .listening else { return }
        let seconds = microphone.time
        end()
        guard let data = microphone.finish() else {
            phase = .idle
            showing = false
            onMusic?(.normal)
            onProblem?("That was too short to understand.")
            return
        }
        onMusic?(.low)
        if settings.sounds { tones.play(.done) }
        Haptics.tap(settings)
        phase = .working
        onRecording?(data, seconds)
    }

    func cancel(because reason: String? = nil) {
        showing = false
        guard phase == .listening else {
            if phase == .working {
                forget()
                onCancel?()
            }
            return
        }
        end()
        microphone.cancel()
        phase = .idle
        onMusic?(.normal)
        if let reason {
            Haptics.problem(settings)
            onProblem?(reason)
        }
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        meter.strength = 0
        holding = false
        speaking = false
    }

    /// A first song plays while the DJ is still working on the rest: out of the way.
    func musicStarted() {
        showing = false
        onMusic?(.normal)
    }

    /// The DJ has answered (or failed).
    func answered(ok: Bool) {
        guard phase != .listening else { return }
        phase = .idle
        showing = false
        heard = nil
        onMusic?(.normal)
        if UIApplication.shared.applicationState == .active { microphone.prepare() }      // ready for the next one
        if ok { Haptics.done(settings) } else { failed() }
    }

    /// Nothing came of it, and there is nothing to say about that.
    func forget() {
        guard phase == .working else { return }
        phase = .idle
        showing = false
        heard = nil
        onMusic?(.normal)
    }

    func failed() {
        Haptics.problem(settings)
        if settings.sounds { tones.play(.problem) }
    }

    /// Text requests show the same "working" state.
    func beginWorking(on text: String?) {
        heard = text
        phase = .working
    }

    // MARK: the button

    private var pressedAt: Date?

    /// The finger came down on the microphone button.
    func press() {
        guard pressedAt == nil else { return }
        pressedAt = Date()
        if phase == .listening { return }
        begin()
        let at = pressedAt
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if self.pressedAt == at, at != nil, self.phase == .listening { self.holding = true }
        }
    }

    /// ... and went up again. A tap leaves the microphone open, holding it means push-to-talk.
    func release() {
        guard let at = pressedAt else { return }
        pressedAt = nil
        if holding {
            finish()
        } else if phase == .listening, microphone.time > 0.6, Date().timeIntervalSince(at) < 0.45 {
            finish()        // a second tap: send now
        }
    }

    /// The whole button in one call: VoiceOver, Siri, the steering wheel, cardj://listen.
    func toggle() { phase == .listening ? finish() : begin() }
}
