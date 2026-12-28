import AVFoundation

/// What the talk screen needs from a microphone. The tests use a scripted one.
@MainActor
protocol Microphone: AnyObject {
    /// Makes everything ready, so that `start` starts at once.
    func prepare()
    func start() throws
    /// Seconds since `start`; goes on after the end.
    var time: Double { get }
    /// Average power now, in dBFS.
    func level() -> Float
    /// What was recorded so far (since the last cut), as a complete m4a; recording goes on without a gap.
    /// nil: not possible right now, and nothing has changed.
    func cut() -> Data?
    /// False once a cut has been followed by dead silence: then there are no more cuts on this phone.
    var cutsWork: Bool { get }
    /// Ends the recording and returns what came after the last cut.
    func finish() -> Data?
    func cancel()
    /// The audio system or the route changed: what was prepared is no longer good.
    func discard()
}

/// The phone's own microphone. Requests are 16 kHz mono AAC, a few dozen kilobytes.
@MainActor
final class PhoneMicrophone: Microphone {
    private let session: MicrophoneSession
    private var recorder: AVAudioRecorder?
    /// Ready to take over: a recording can only be read once its recorder has stopped, so at a cut the next one starts first.
    private var spare: AVAudioRecorder?
    private var began = ProcessInfo.processInfo.systemUptime
    private var number = 0
    /// The level at a cut, and when that was: the next recorder needs a moment before it measures anything.
    private var held: Float = -90
    private var cutAt = -1.0
    private(set) var cutsWork = true

    init(session: MicrophoneSession) { self.session = session }

    /// Only where the microphone may stay ready between requests (see AudioSession).
    func prepare() {
        guard recorder == nil, session.isReady, AVAudioSession.sharedInstance().recordPermission == .granted else { return }
        recorder = try? make()
    }

    private func make() throws -> AVAudioRecorder {
        number = (number + 1) % 4
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("request-\(number).m4a")
        let format: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                     AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        let r = try AVAudioRecorder(url: file, settings: format)
        r.isMeteringEnabled = true
        r.prepareToRecord()
        return r
    }

    func start() throws {
        do {
            try session.listen()
            if recorder?.record() != true {
                // nothing prepared, or it went stale: a fresh one
                recorder = try make()
                guard recorder?.record() == true else { throw AppError.server("The microphone isn't available right now. Is another app using it?") }
            }
        } catch {
            close()
            throw error
        }
        began = ProcessInfo.processInfo.systemUptime
        cutAt = -1
        prepareSpare()
    }

    private func prepareSpare() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, self.spare == nil, self.recorder?.isRecording == true else { return }
            self.spare = try? self.make()
        }
    }

    var time: Double { ProcessInfo.processInfo.systemUptime - began }

    func level() -> Float {
        guard let r = recorder, r.isRecording else { return -90 }
        r.updateMeters()
        let level = r.averagePower(forChannel: 0)
        let sinceCut = cutAt < 0 ? 9 : time - cutAt
        // without this, a dip here would look like a quieter car, and the next bit of road noise like speech
        if sinceCut < 0.15 || (sinceCut < 0.4 && level < -75) { return held }
        // no room is that quiet: the second recorder runs, but hears nothing
        if sinceCut < 0.6 && level < -100 { cutsWork = false }
        held = level
        return level
    }

    func cut() -> Data? {
        guard cutsWork, let old = recorder, old.isRecording, let next = spare else { return nil }
        spare = nil
        guard next.record() else { return nil }         // the first one just goes on
        old.stop()
        recorder = next
        cutAt = time
        prepareSpare()
        return read(old)
    }

    private func read(_ r: AVAudioRecorder) -> Data? { (try? Data(contentsOf: r.url)).map(M4A.slim) }

    func finish() -> Data? {
        let r = recorder
        r?.stop()
        close()
        return r.flatMap(read)
    }

    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
        close()
    }

    /// The car gets its music channel back before anything becomes louder.
    private func close() {
        recorder = nil
        spare = nil
        session.rest()
    }

    func discard() {
        guard recorder?.isRecording != true else { return }
        recorder = nil
        spare = nil
    }
}

#if DEBUG
/// Quiet, some "speech", quiet: for the UI tests, where there is no microphone.
@MainActor
final class ScriptedMicrophone: Microphone {
    /// Counts the readings instead of the seconds: a test machine that hangs for a moment must not miss the speech.
    private var readings = 0
    private var ended: Date?

    func prepare() {}
    func start() throws {
        readings = 0
        ended = nil
    }

    var time: Double { Double(readings) * 0.05 + (ended.map { Date().timeIntervalSince($0) } ?? 0) }

    func level() -> Float {
        readings += 1
        let t = time
        guard t > 2.5, t < 5.5 else { return -52 + Float.random(in: -2...2) }
        return -24 + 7 * Float(sin(t * 13)) + Float.random(in: -3...3)
    }

    let cutsWork = true
    func cut() -> Data? { Data(repeating: 7, count: 6000) }

    func finish() -> Data? {
        ended = Date()
        return Data(repeating: 8, count: 6000)
    }

    func cancel() { ended = Date() }
    func discard() {}
}
#endif
