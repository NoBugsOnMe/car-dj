import AVFoundation
import Foundation

/// Ties it together: the audio session, the mic button, requests to the DJ and what to do with its answers.
@MainActor
final class AppModel: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = AppModel()

    let settings = Settings.shared
    let player: Player
    @Published var summary = "Tap the mic and ask for some music."
    @Published var heard: String?
    @Published var isRecording = false
    @Published var isBusy = false
    @Published var error: String?

    private var recorder: AVAudioRecorder?
    private var recordURL: URL { FileManager.default.temporaryDirectory.appendingPathComponent("request.m4a") }
    private let speech = AVSpeechSynthesizer()
    private var askingMore = false
    private var firstID: String?
    private var maxTimer: Timer?
    private var dj: DJClient { DJClient(settings: settings) }

    override private init() {
        player = Player(settings: Settings.shared)
        super.init()
        speech.delegate = self
        configureSession()
        player.onTrackStarted = { [weak self] t in self?.dj.played(t.id) }
        player.onQueueLow = { [weak self] in self?.askForMore() }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                               queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            if type == .ended, opts?.contains(.shouldResume) == true {
                Task { @MainActor in
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self?.player.play()
                }
            }
        }
    }

    /// One session for playing and recording: music goes to the car over Bluetooth (A2DP), the request is
    /// recorded with the phone's own mic (no hands-free profile, so the music keeps its quality).
    private func configureSession() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
            try s.setActive(true)
        } catch {
            self.error = "Audio session: \(error.localizedDescription)"
        }
    }

    // MARK: mic button

    func micTapped() {
        isRecording ? stopAndSend() : startRecording()
    }

    func startRecording() {
        guard settings.isConfigured else { error = AppError.notConfigured.localizedDescription; return }
        dj.warm()
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            Task { @MainActor in
                if ok {
                    self.beginRecording()
                } else {
                    self.error = "Microphone access is off (iOS Settings → Car DJ)."
                }
            }
        }
    }

    private func beginRecording() {
        let s = AVAudioSession.sharedInstance()
        if let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? s.setPreferredInput(mic)
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                       AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        // the mic hears the car's speakers: silence the DJ's voice and mute the music while you speak
        // (the car-noise calibration showed announcements and music ending up in the transcripts)
        voicePlayer?.stop()
        voicePlayer = nil
        speech.stopSpeaking(at: .immediate)
        player.volume = 0
        do {
            recorder = try AVAudioRecorder(url: recordURL, settings: settings)
            recorder?.record()
            isRecording = true
            error = nil
            maxTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
                Task { @MainActor in if self?.isRecording == true { self?.stopAndSend() } }
            }
        } catch {
            player.volume = 1
            self.error = "Recording failed: \(error.localizedDescription)"
        }
    }

    func stopAndSend() {
        maxTimer?.invalidate()
        recorder?.stop()
        recorder = nil
        isRecording = false
        player.volume = 1
        guard let data = try? Data(contentsOf: recordURL), data.count > 2000 else { return }
        Task { await send(audio: data) }
    }

    // MARK: requests

    /// Text request (Siri shortcut, the text field). Returns the DJ's one-line answer.
    @discardableResult
    func ask(_ text: String) async -> String {
        await send(text: text)
        return error ?? summary
    }

    private func send(text: String? = nil, audio: Data? = nil) async {
        guard settings.isConfigured else { error = AppError.notConfigured.localizedDescription; return }
        isBusy = true
        error = nil
        heard = text
        firstID = nil
        do {
            try await dj.command(text: text, audio: audio, nowPlaying: player.current?.id) { [weak self] event in
                self?.handle(event)
            }
        } catch {
            self.error = error.localizedDescription
        }
        isBusy = false
    }

    /// The early track (played at once while the planner thinks), then the whole answer.
    private func handle(_ event: DJClient.Event) {
        switch event {
        case .first(let id, let track):
            firstID = id
            player.replaceAll([id], known: track.map { [$0] } ?? [])
            summary = "Starting with something that fits…"
        case .result(let a):
            apply(a, firstID: firstID)
        }
    }

    private func apply(_ a: DJClient.Answer, firstID: String?) {
        if let h = a.heard { heard = h }
        summary = a.summary
        switch a.replace {
        case "now":
            if let f = firstID, a.ids.first == f {
                player.replaceAfterCurrent(Array(a.ids.dropFirst()), known: a.tracks)
            } else if a.intent == "skip" && a.ids.isEmpty {
                player.next()
            } else {
                player.replaceAll(a.ids, known: a.tracks)
            }
        case "after_current":
            player.replaceAfterCurrent(a.ids, known: a.tracks)
        case "append":
            player.append(a.ids, known: a.tracks)
        default:
            if a.intent == "stop" { player.pause() }
        }
        if settings.announce && !a.summary.isEmpty && a.intent != "skip" {
            announce(a.summary)
        }
    }

    private func askForMore() {
        guard !askingMore, settings.isConfigured, player.current != nil else { return }
        askingMore = true
        Task {
            defer { askingMore = false }
            if let a = try? await dj.more(), !a.ids.isEmpty {
                player.append(a.ids, known: a.tracks)
            }
        }
    }

    // MARK: spoken summary

    /// Says `text` in the DJ's voice (Kokoro on the PC); the iPhone's best installed voice if the PC can't.
    func announce(_ text: String, voice: String? = nil) {
        let v = voice ?? settings.djVoice
        Task {
            guard !isRecording else { return }
            if v != "iphone", let wav = try? await dj.say(text, voice: v), !isRecording,
               let p = try? AVAudioPlayer(data: wav) {
                voicePlayer = p
                p.delegate = self
                player.volume = 0.25
                p.play()
            } else {
                speakOnPhone(text)
            }
        }
    }

    private func speakOnPhone(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        u.voice = Self.bestPhoneVoice
        player.volume = 0.25
        speech.speak(u)
    }

    /// The best English voice installed (Premium, then Enhanced; download them in iOS Settings →
    /// Accessibility → Spoken Content → Voices), female first.
    static let bestPhoneVoice: AVSpeechSynthesisVoice? = {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            let q = v.quality == .premium ? 0 : v.quality == .enhanced ? 1 : 2
            return q * 10 + (v.gender == .female ? 0 : 1) + (v.language == "en-US" ? 0 : 2)
        }
        return en.min { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    private var voicePlayer: AVAudioPlayer?

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.isRecording { self.player.volume = 1 } }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if !self.isRecording { self.player.volume = 1 }
            self.voicePlayer = nil
        }
    }

    func voices() async -> [(id: String, name: String)] {
        (try? await dj.voices()) ?? []
    }

    // MARK: settings screen

    func testConnection() async -> String {
        var out: [String] = []
        do { try await Subsonic(settings: settings).ping(); out.append("Navidrome: OK") }
        catch { out.append("Navidrome: \(error.localizedDescription)") }
        do { out.append("DJ: OK, " + (try await dj.health())) }
        catch { out.append("DJ: \(error.localizedDescription)") }
        return out.joined(separator: "\n")
    }
}
