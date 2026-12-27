import AVFoundation

/// What the talk screen needs from a microphone. The tests use a scripted one.
@MainActor
protocol Microphone: AnyObject {
    /// Makes everything ready, so that `start` starts at once.
    func prepare()
    func start() throws
    /// Seconds recorded so far.
    var time: Double { get }
    /// Average power now, in dBFS.
    func level() -> Float
    /// Ends the recording and returns it (m4a); nil when there is nothing worth sending.
    func finish() -> Data?
    func cancel()
    /// The audio system or the route changed: what was prepared is no longer good.
    func discard()
}

/// The phone's own microphone. Requests are 16 kHz mono AAC, a few dozen kilobytes.
@MainActor
final class PhoneMicrophone: Microphone {
    private var recorder: AVAudioRecorder?
    private var began = Date()
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("request.m4a")

    func prepare() {
        guard recorder == nil, AVAudioSession.sharedInstance().recordPermission == .granted else { return }
        recorder = try? make()
    }

    private func make() throws -> AVAudioRecorder {
        let format: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                     AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        let r = try AVAudioRecorder(url: file, settings: format)
        r.isMeteringEnabled = true
        r.prepareToRecord()
        return r
    }

    func start() throws {
        let s = AVAudioSession.sharedInstance()
        try? s.setActive(true)
        if let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }), s.preferredInput?.portType != .builtInMic {
            try? s.setPreferredInput(mic)
        }
        if recorder?.record() != true {
            // nothing prepared, or it went stale: a fresh one
            recorder = try make()
            guard recorder?.record() == true else {
                recorder = nil
                throw AppError.server("The microphone isn't available right now. Is another app using it?")
            }
        }
        began = Date()
    }

    var time: Double { recorder?.isRecording == true ? recorder?.currentTime ?? 0 : Date().timeIntervalSince(began) }

    func level() -> Float {
        guard let r = recorder, r.isRecording else { return -90 }
        r.updateMeters()
        return r.averagePower(forChannel: 0)
    }

    func finish() -> Data? {
        recorder?.stop()
        recorder = nil
        guard let data = try? Data(contentsOf: file), data.count > 2000 else { return nil }
        return data
    }

    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
    }

    func discard() {
        guard recorder?.isRecording != true else { return }
        recorder = nil
    }
}

#if DEBUG
/// Quiet, two seconds of "speech", quiet: for the UI tests, where there is no microphone.
@MainActor
final class ScriptedMicrophone: Microphone {
    private var began = Date()

    func prepare() {}
    func start() throws { began = Date() }
    var time: Double { Date().timeIntervalSince(began) }

    func level() -> Float {
        let t = time
        guard t > 0.7, t < 3.2 else { return -52 + Float.random(in: -2...2) }
        return -24 + 7 * Float(sin(t * 13)) + Float.random(in: -3...3)
    }

    func finish() -> Data? { Data(repeating: 7, count: 6000) }
    func cancel() {}
    func discard() {}
}
#endif
