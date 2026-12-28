import AVFoundation
import XCTest
@testable import CarDJ

/// Which category the audio session has while nobody is listening, and what Settings says about the output.
final class RestTests: XCTestCase {
    func testRecordingModeOnlyWhereItSoundsTheSame() {
        XCTAssertEqual(AudioSession.atRest(output: .bluetoothA2DP, keepReady: true), .playAndRecord)
        XCTAssertEqual(AudioSession.atRest(output: .bluetoothA2DP, keepReady: false), .playback)
        let others: [AVAudioSession.Port?] = [.carAudio, .bluetoothHFP, .bluetoothLE, .builtInSpeaker, .builtInReceiver, .headphones, .airPlay, .usbAudio, nil]
        for port in others {
            for ready in [true, false] {
                XCTAssertEqual(AudioSession.atRest(output: port, keepReady: ready), .playback, port?.rawValue ?? "none")
            }
        }
    }

    func testWhatCountsAsOutside() {
        for port in [AVAudioSession.Port.carAudio, .bluetoothA2DP, .headphones, .usbAudio] { XCTAssertTrue(AudioSession.isOutside(port), port.rawValue) }
        for port in [AVAudioSession.Port.builtInSpeaker, .builtInReceiver] { XCTAssertFalse(AudioSession.isOutside(port), port.rawValue) }
        XCTAssertFalse(AudioSession.isOutside(nil))
    }

    func testOutputInWords() {
        XCTAssertEqual(AudioSession.describe(.carAudio, hz: 48000, channels: 2), "CarPlay, 48 kHz, stereo")
        XCTAssertEqual(AudioSession.describe(.bluetoothA2DP, hz: 44100, channels: 2), "Bluetooth music, 44.1 kHz, stereo")
        XCTAssertEqual(AudioSession.describe(.bluetoothHFP, hz: 16000, channels: 1), "Bluetooth phone call, 16 kHz, mono")
        XCTAssertEqual(AudioSession.describe(nil, hz: 0, channels: 0), "None")
    }
}

/// The audio session and the recorders of the test phone.
@MainActor
final class MicrophoneTests: XCTestCase {
    private final class SessionLog: MicrophoneSession {
        var calls: [String] = []
        let isReady = true
        func listen() throws { calls.append("listen") }
        func rest() { calls.append("rest") }
    }

    private let system = AVAudioSession.sharedInstance()

    private func settings() -> Settings {
        Settings(defaults: UserDefaults(suiteName: "session-tests-" + UUID().uuidString)!, environment: ["CARDJ_TEST": "1"])
    }

    override func tearDown() async throws { try? system.setCategory(.playback) }

    func testRecordingModeOnlyWhileListening() throws {
        let session = AudioSession(settings: settings())
        XCTAssertEqual(system.category, .playback)
        XCTAssertFalse(session.isReady)
        var switches = 0
        session.onSwitch = { switches += 1 }
        try session.listen()
        XCTAssertEqual(system.category, .playAndRecord)
        XCTAssertFalse(system.categoryOptions.contains(.allowBluetooth), "that would allow a phone call's sound")
        XCTAssertTrue(system.categoryOptions.contains(.allowBluetoothA2DP))
        session.rest()
        XCTAssertEqual(system.category, AudioSession.atRest(output: AudioSession.output, keepReady: true))
        XCTAssertEqual(system.category, .playback, "\(AudioSession.outputText)")
        XCTAssertEqual(switches, 2)
        print("sound output: \(AudioSession.outputText); back to music in \(session.restTook) ms")
    }

    /// The recorders in a row: nothing is lost at a cut, and only the end of the recording gives the music channel back.
    func testCutLosesNothing() async throws {
        guard system.recordPermission == .granted else { throw XCTSkip("no permission to use the microphone") }
        try system.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
        try system.setActive(true)
        let session = SessionLog(), mic = PhoneMicrophone(session: session)
        mic.prepare()
        do { try mic.start() } catch { throw XCTSkip("no microphone here: \(error)") }
        try await Task.sleep(nanoseconds: 900_000_000)
        let first = try XCTUnwrap(mic.cut(), "the second recorder didn't start")
        try await Task.sleep(nanoseconds: 900_000_000)
        let second = try XCTUnwrap(mic.cut())
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(session.calls, ["listen"], "a cut doesn't close the microphone")
        let whole = mic.time
        let rest = try XCTUnwrap(mic.finish())
        XCTAssertEqual(session.calls, ["listen", "rest"])
        let lengths = try [first, second, rest].map(seconds)
        print("recorded \(lengths) of \(whole) s, \(first.count) bytes")
        XCTAssertEqual(lengths.reduce(0, +), whole, accuracy: 0.45)
        XCTAssertGreaterThan(lengths[1], 0.6)
        try mic.start()
        mic.cancel()
        XCTAssertEqual(session.calls, ["listen", "rest", "listen", "rest"])
    }

    private func seconds(_ data: Data) throws -> Double {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try data.write(to: url)
        let f = try AVAudioFile(forReading: url)
        return Double(f.length) / f.processingFormat.sampleRate
    }
}
