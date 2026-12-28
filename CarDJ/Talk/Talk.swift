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

    enum Music { case silent, low, normal }

    /// What was said. In several parts when it was cut at pauses; the DJ puts them together again.
    struct Recording {
        var parts: [Data]
        /// The same for everything that is sent about one spoken request.
        var ticket: String
        var seconds: Double
        var cuts = 0
        var lastWord: Date?
        /// Milliseconds from the tap until the microphone was open.
        var opened: Int?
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

    /// How loud the music should be: silent while you speak, low while the DJ thinks, then normal again.
    var onMusic: ((Music) -> Void)?
    /// You have finished: the whole recording.
    var onRecording: ((Recording) -> Void)?
    /// Whether the DJ can take a request back when you go on speaking after it was sent at a pause.
    var maySendAhead: () -> Bool = { false }
    /// A short pause: probably the whole recording. What comes back is reported with `aheadHeard` and `aheadReturned`.
    var onAhead: ((Recording) -> Void)?
    /// You went on speaking, so that answer is of no use.
    var onAheadDropped: (() -> Void)?
    /// It was the whole request: use its answer.
    var onAheadUsed: ((Recording) -> Void)?
    /// Called off after the DJ had been sent something.
    var onForget: ((String) -> Void)?
    var onProblem: ((String) -> Void)?
    /// Cancelled while the DJ was still working on it.
    var onCancel: (() -> Void)?

    let microphone: Microphone
    private let settings: Settings
    private let clockwork: Bool
    private let tones = Tones()
    private var detector = EndOfSpeech()
    private var headStart = HeadStart()
    private var parts: [Data] = []
    private var ticket = ""
    private var seenPauses = 0
    private var ended = false
    /// The microphone is off, and the answer to what was sent at the pause is due.
    private var awaitingAnswer = false
    /// The words of what was sent at the pause.
    private var aheadWords: String?
    private var timer: Timer?
    private var asking = false
    private var opened: Int?

    /// `clockwork`: off for the tests, which call `tick` themselves.
    init(settings: Settings, microphone: Microphone, clockwork: Bool = true) {
        self.settings = settings
        self.microphone = microphone
        self.clockwork = clockwork
    }

    var isListening: Bool { phase == .listening }

    // MARK: start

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
        let tapped = ProcessInfo.processInfo.systemUptime
        onMusic?(.silent)
        do {
            try microphone.start()
        } catch {
            settle()            // the DJ may have been working on something before
            failed()            // to be heard, too: this may have been the steering wheel
            onProblem?(error.localizedDescription)
            return
        }
        opened = Int(((ProcessInfo.processInfo.systemUptime - tapped) * 1000).rounded())
        Haptics.listen(settings)
        if settings.sounds { tones.play(.listen) }
        switch settings.pause {
        case .short: detector = EndOfSpeech(.short)
        case .normal: detector = EndOfSpeech(.normal)
        case .long: detector = EndOfSpeech(.long)
        }
        if !settings.autoStop { detector.leaveTheEndToYou() }
        headStart = HeadStart()
        if settings.pause == .long { headStart.sure = 1.1 }         // someone who likes to think
        parts = []
        ticket = UUID().uuidString
        seenPauses = 0
        ended = false
        awaitingAnswer = false
        aheadWords = nil
        heard = nil
        speaking = false
        phase = .listening
        showing = true
        guard clockwork else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: listening, twenty times a second

    func tick() {
        guard phase == .listening || awaitingAnswer else {
            timer?.invalidate()
            timer = nil
            return
        }
        if phase == .listening { listen() }
        if phase == .listening || awaitingAnswer { goOn() }
    }

    private func listen() {
        let now = microphone.time
        let state = detector.feed(microphone.level(), at: now)
        meter.strength = detector.strength
        if speaking != (state == .speaking) { speaking = state == .speaking }
        if now >= detector.rule.limit { ended = true }
        guard settings.autoStop && !holding else { return }
        if headStart.call != .none && saidMore {
            headStart.spokeAgain()
            detector.backToUsual()
            onAheadDropped?()
        }
        if detector.pauses > seenPauses {
            seenPauses = detector.pauses
            if maySendAhead(), headStart.mayCut, let part = microphone.cut() {
                parts.append(part)
                headStart.sent(at: now)
                aheadWords = nil
                onAhead?(recording)
            }
        }
        switch state {
        case .finished: ended = true
        case .silence: cancel(because: "I didn't hear anything.")
        default: break
        }
    }

    private func goOn() {
        let silence = detector.began == nil ? 0 : microphone.time - detector.lastVoice
        switch headStart.next(silence: silence, ended: ended, now: microphone.time) {
        case .listen: break
        case .useAnswer: useAnswer()
        case .waitForAnswer: if phase == .listening { waitForAnswer() }
        case .sendAll: sendAll()
        }
    }

    /// Something was said after the last cut.
    private var saidMore: Bool { detector.lastVoice > headStart.cutAt }

    /// The DJ has understood what was sent at the last pause.
    func aheadHeard(_ words: String) {
        guard headStart.call == .out else { return }
        aheadWords = words
        if awaitingAnswer { heard = words }
    }

    /// What came of it. `pause`: with `wait`, the silence after which everything should be sent.
    func aheadReturned(_ c: HeadStart.Call, pause: Double? = nil) {
        guard headStart.call == .out else { return }
        headStart.returned(c)
        if c == .wait {
            detector.end(after: min(max(pause ?? HeadStart.longPause, headStart.sure), HeadStart.longPause))
            heard = aheadWords
        }
        if awaitingAnswer { goOn() }
    }

    private var recording: Recording {
        let lastWord = detector.began == nil ? nil : Date().addingTimeInterval(detector.lastVoice - microphone.time)
        return Recording(parts: parts, ticket: ticket, seconds: microphone.time, cuts: headStart.cuts, lastWord: lastWord, opened: opened)
    }

    // MARK: the end

    private func useAnswer() {
        let r = recording
        if phase == .listening { microphone.cancel() }
        stopped(quietly: true)
        onAheadUsed?(r)
    }

    private func waitForAnswer() {
        // nothing was said since the cut, so there is nothing new to keep
        microphone.cancel()
        stopped()
        heard = aheadWords
        awaitingAnswer = true
    }

    /// `withRest`: what came after the last cut belongs to it, even if it didn't look like speech.
    private func sendAll(withRest: Bool = false) {
        if phase == .listening {
            let rest = microphone.finish()
            if let rest, parts.isEmpty || withRest || saidMore { parts.append(rest) }
        }
        let r = recording
        guard !r.parts.isEmpty, r.seconds >= 0.5 else {
            settle()
            onProblem?("That was too short to understand.")
            return
        }
        stopped()
        onRecording?(r)
    }

    /// The microphone is off; the DJ has the word. `quietly`: its answer is there already and says enough.
    private func stopped(quietly: Bool = false) {
        let wasListening = phase == .listening
        awaitingAnswer = false
        meter.strength = 0
        holding = false
        speaking = false
        phase = .working
        guard wasListening, !quietly else { return }
        onMusic?(.low)
        if settings.sounds { tones.play(.done) }
        Haptics.tap(settings)
    }

    /// Send what was said so far, now.
    func finish() {
        guard phase == .listening else { return }
        if headStart.call == .none || saidMore || microphone.time - headStart.cutAt > 0.5 {
            sendAll(withRest: true)
        } else {
            // all of it was sent a moment ago
            ended = true
            goOn()
        }
    }

    func cancel(because reason: String? = nil) {
        guard phase != .idle else {
            showing = false
            return
        }
        let sent = phase == .working || headStart.cuts > 0 ? ticket : "", wasWorking = phase == .working
        if phase == .listening { microphone.cancel() }
        settle()
        if wasWorking { onCancel?() }
        if !sent.isEmpty { onForget?(sent) }
        if let reason {
            Haptics.problem(settings)
            onProblem?(reason)
        }
    }

    /// A first song plays while the DJ is still working on the rest: out of the way.
    func musicStarted() {
        showing = false
        onMusic?(.normal)
    }

    /// The DJ has answered (or failed).
    func answered(ok: Bool) {
        guard phase != .listening else { return }
        settle()
        if ok { Haptics.done(settings) } else { failed() }
        // ready for the next request, once the music has started
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self.phase == .idle, UIApplication.shared.applicationState == .active { self.microphone.prepare() }
        }
    }

    /// Nothing came of it, and there is nothing to say about that.
    func forget() {
        if phase == .working { settle() }
    }

    /// Back to the beginning.
    private func settle() {
        awaitingAnswer = false
        headStart = HeadStart()
        ticket = ""
        meter.strength = 0
        holding = false
        speaking = false
        phase = .idle
        showing = false
        heard = nil
        onMusic?(.normal)
    }

    func failed() {
        Haptics.problem(settings)
        if settings.sounds { tones.play(.problem) }
    }

    /// Text requests show the same "working" state. They may come from outside (Siri, a link) while the microphone is open.
    func beginWorking(on text: String?) {
        if phase == .listening { microphone.cancel() }
        settle()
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
            guard self.pressedAt == at, at != nil, self.phase == .listening else { return }
            self.holding = true
            self.detector.leaveTheEndToYou()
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
