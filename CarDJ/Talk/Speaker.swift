import AVFoundation

/// The DJ talking: a natural voice from the PC, or the phone's best installed voice when the PC can't.
@MainActor
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    /// The music is lowered while the DJ talks.
    var onTalking: ((Bool) -> Void)?

    private let settings: Settings
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var fetching: Task<Void, Never>?

    init(settings: Settings) {
        self.settings = settings
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String, voice: String? = nil) {
        stop()
        let voice = voice ?? settings.djVoice
        guard voice != "iphone" else { return sayOnPhone(text) }
        fetching = Task { [weak self] in
            guard let self else { return }
            let wav = try? await DJClient(settings: self.settings).say(text, voice: voice)
            guard !Task.isCancelled else { return }
            if let wav, let p = try? AVAudioPlayer(data: wav) {
                self.player = p
                p.delegate = self
                self.onTalking?(true)
                p.play()
            } else {
                self.sayOnPhone(text)
            }
        }
    }

    func stop() {
        fetching?.cancel()
        fetching = nil
        guard player != nil || synthesizer.isSpeaking else { return }
        player?.stop()
        player = nil
        synthesizer.stopSpeaking(at: .immediate)
        onTalking?(false)
    }

    private func sayOnPhone(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        u.voice = Self.bestPhoneVoice
        onTalking?(true)
        synthesizer.speak(u)
    }

    /// The best English voice installed (Premium, then Enhanced), female first.
    static let bestPhoneVoice: AVSpeechSynthesisVoice? = {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            let q = v.quality == .premium ? 0 : v.quality == .enhanced ? 1 : 2
            return q * 10 + (v.gender == .female ? 0 : 1) + (v.language == "en-US" ? 0 : 2)
        }
        return english.min { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    private func finished() {
        player = nil
        onTalking?(false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.player === p { self.finished() } }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }
}
