import AVFoundation
import XCTest
@testable import CarDJ

/// Plays the listener: speaks at the given times, on a clock that the test turns by hand.
@MainActor
private final class Stage: Microphone {
    var time = 0.0
    var speech: [ClosedRange<Double>] = []
    /// The second recorder starts.
    var cutsWork = true
    /// iOS doesn't allow recording: the app isn't in front.
    var locked = false
    var onClose: (() -> Void)?
    private(set) var running = false
    private var parts = 0

    func prepare() {}
    func start() throws {
        if locked { throw AppError.server("The microphone isn't available") }
        time = 0
        parts = 0
        running = true
    }

    func level() -> Float {
        speech.contains { $0.contains(time) } ? -22 + 3 * Float(sin(time * 20)) : -52 + Float(sin(time * 31))
    }

    func cut() -> Data? {
        guard cutsWork else { return nil }
        parts += 1
        return Data("part \(parts)".utf8)
    }

    func finish() -> Data? {
        cancel()
        return Data("rest".utf8)
    }

    func cancel() {
        running = false
        onClose?()
    }
    func discard() {}
}

@MainActor
final class TalkTests: XCTestCase {
    private var stage: Stage!
    private var talk: Talk!
    private var settings: Settings!
    private var ahead: [Talk.Recording] = [], used: [Talk.Recording] = [], sent: [Talk.Recording] = []
    private var dropped = 0, forgotten: [String] = [], problems: [String] = []
    /// What happens to the sound, in order.
    private var events: [String] = []

    override func setUp() async throws {
        let name = "talk-tests-" + UUID().uuidString
        settings = Settings(defaults: UserDefaults(suiteName: name)!, environment: ["CARDJ_TEST": "1"])
        settings.sounds = false
        settings.haptics = false
        stage = Stage()
        talk = Talk(settings: settings, microphone: stage, clockwork: false)
        talk.maySendAhead = { true }
        talk.onAhead = { [weak self] in self?.ahead.append($0) }
        talk.onAheadUsed = { [weak self] in
            self?.events.append("answer")
            self?.used.append($0)
        }
        talk.onMusic = { [weak self] in self?.events.append("music \($0)") }
        stage.onClose = { [weak self] in self?.events.append("microphone off") }
        talk.onAheadDropped = { [weak self] in self?.dropped += 1 }
        talk.onRecording = { [weak self] in self?.sent.append($0) }
        talk.onForget = { [weak self] in self?.forgotten.append($0) }
        talk.onProblem = { [weak self] in self?.problems.append($0) }
    }

    private func words(_ r: Talk.Recording?) -> [String] { r?.parts.map { String(decoding: $0, as: UTF8.self) } ?? [] }

    /// Speaks at these times and lets the clock run until `end`, or until something happens.
    private func listen(_ speech: [ClosedRange<Double>]) {
        stage.speech = speech
        talk.begin()
    }

    private func run(to end: Double, until done: () -> Bool = { false }) {
        while stage.time < end - 0.001, !done() {
            stage.time += 0.05
            talk.tick()
        }
    }

    // MARK: sent at the first pause

    func testAnswerIsUsedWhenNothingFollows() {
        listen([1...2.5])
        run(to: 2.75)
        XCTAssertTrue(ahead.isEmpty, "not before the pause")
        run(to: 3)
        XCTAssertEqual(ahead.count, 1)
        XCTAssertEqual(words(ahead.first), ["part 1"])
        talk.aheadHeard("play jazz")
        talk.aheadReturned(.answer)
        XCTAssertTrue(used.isEmpty, "only after 0.6 s of silence")
        XCTAssertTrue(stage.running)
        run(to: 9) { !used.isEmpty }
        XCTAssertEqual(stage.time, 3.1, accuracy: 0.11)
        XCTAssertEqual(used.first?.ticket, ahead.first?.ticket)
        XCTAssertFalse(stage.running)
        XCTAssertEqual(talk.phase, .working)
        run(to: 9)
        XCTAssertTrue(sent.isEmpty, "nothing is sent twice")
        XCTAssertEqual(used.count, 1)
        talk.answered(ok: true)
        XCTAssertEqual(talk.phase, .idle)
    }

    func testLongPauseSettingLeavesMoreTime() {
        settings.pause = .long
        listen([1...2.5])
        run(to: 3)
        talk.aheadReturned(.answer)
        run(to: 9) { !used.isEmpty }
        XCTAssertEqual(stage.time, 3.6, accuracy: 0.11)
    }

    func testAnswerIsThrownAwayWhenMoreFollows() {
        listen([1...2, 2.5...3.6])
        run(to: 2.45)
        XCTAssertEqual(ahead.count, 1)
        talk.aheadReturned(.answer)
        run(to: 3.6)
        XCTAssertEqual(dropped, 1)
        XCTAssertTrue(used.isEmpty)
        run(to: 4.05)
        XCTAssertEqual(ahead.count, 2)
        XCTAssertEqual(words(ahead.last), ["part 1", "part 2"], "everything is sent again")
        XCTAssertEqual(ahead[0].ticket, ahead[1].ticket)
        talk.aheadReturned(.answer)
        run(to: 9) { !used.isEmpty }
        XCTAssertEqual(words(used.first), ["part 1", "part 2"])
        XCTAssertTrue(sent.isEmpty)
    }

    func testMorePatienceWhenTheDJExpectsMore() {
        listen([1...2.5])
        run(to: 3)
        talk.aheadHeard("play the album")
        talk.aheadReturned(.wait)
        XCTAssertEqual(talk.heard, "play the album")
        run(to: 9) { !sent.isEmpty }
        XCTAssertEqual(stage.time, 2.5 + 1.3, accuracy: 0.11)
        XCTAssertEqual(words(sent.first), ["part 1"], "the DJ has heard that already, and there was nothing more")
        XCTAssertEqual(sent.first?.ticket, ahead.first?.ticket)
        XCTAssertEqual(sent.first?.cuts, 1)
    }

    func testTheDJSaysHowMuchSilenceIsEnough() {
        for (asked, expected) in [(0.6, 0.6), (0.85, 0.85), (0.1, 0.6), (9, 1.3)] {
            sent = []
            listen([1...2.5])
            run(to: 2.95)
            talk.aheadReturned(.wait, pause: asked)
            run(to: 9) { !sent.isEmpty }
            XCTAssertEqual(stage.time, 2.5 + expected, accuracy: 0.11, "\(asked)")
            talk.answered(ok: true)
        }
    }

    func testThatPauseIsForgottenWhenMoreIsSaid() {
        listen([1...2, 2.5...3.5])
        run(to: 2.4)
        talk.aheadReturned(.wait, pause: 0.6)
        run(to: 9) { talk.phase != .listening }
        XCTAssertEqual(stage.time, 3.5 + 0.85, accuracy: 0.11)
        XCTAssertEqual(ahead.count, 2)
    }

    func testTheRestAfterWaiting() {
        listen([1...2, 3...4])          // a whole second to think
        run(to: 2.5)
        talk.aheadReturned(.wait)
        run(to: 4.45)
        XCTAssertEqual(words(ahead.last), ["part 1", "part 2"])
        talk.aheadReturned(.failed)
        run(to: 9) { !sent.isEmpty }
        XCTAssertEqual(words(sent.first), ["part 1", "part 2"])
    }

    func testTheEndComesBeforeTheAnswer() {
        let cases: [(HeadStart.Call, Bool)] = [(.answer, true), (.wait, false), (.failed, false)]
        for (came, isUsed) in cases {
            ahead = []; used = []; sent = []
            listen([1...2.5])
            run(to: 9) { talk.phase != .listening }
            XCTAssertEqual(stage.time, 2.5 + 0.85, accuracy: 0.11)
            XCTAssertEqual(talk.phase, .working)
            XCTAssertFalse(stage.running)
            XCTAssertTrue(sent.isEmpty, "the answer is on its way")
            talk.aheadHeard("play jazz")
            XCTAssertEqual(talk.heard, "play jazz")
            talk.aheadReturned(came)
            XCTAssertEqual(used.count, isUsed ? 1 : 0)
            XCTAssertEqual(sent.count, isUsed ? 0 : 1)
            if !isUsed { XCTAssertEqual(words(sent.first), ["part 1"]) }
            talk.answered(ok: true)
        }
    }

    func testDoesNotWaitForever() {
        listen([1...2.5])
        run(to: 12) { !sent.isEmpty }
        XCTAssertEqual(stage.time, 2.5 + 0.35 + HeadStart.patience, accuracy: 0.15)
        XCTAssertEqual(words(sent.first), ["part 1"])
        talk.aheadReturned(.answer)
        XCTAssertTrue(used.isEmpty, "too late")
        XCTAssertEqual(sent.count, 1)
    }

    func testAtMostFourCuts() {
        listen((0..<6).map { let t = 1 + Double($0) * 1.4; return t...(t + 0.9) })
        run(to: 12) { !sent.isEmpty }
        XCTAssertEqual(ahead.count, 4)
        XCTAssertEqual(words(sent.first), ["part 1", "part 2", "part 3", "part 4", "rest"])
    }

    // MARK: the car's music channel

    /// With CarPlay the phone-call sound only ends when the microphone is closed: that has to come first, before the music gets
    /// louder again or a new song starts.
    func testMicrophoneIsOffBeforeTheMusicComesBack() {
        func check(_ what: String, _ end: () -> Void) {
            events = []
            used = []
            listen([1...2.5])
            end()
            let off = events.firstIndex(of: "microphone off"), loud = events.firstIndex { $0 != "music silent" && $0 != "microphone off" }
            XCTAssertNotNil(off, what)
            XCTAssertNotNil(loud, what)
            XCTAssertLessThan(off ?? 99, loud ?? 0, "\(what): \(events)")
            XCTAssertEqual(events.first, "music silent", "\(what): silence before the microphone opens")
            talk.answered(ok: true)
        }
        check("called off") {
            run(to: 2)
            talk.cancel()
        }
        check("sent by a tap") {
            run(to: 2)
            talk.finish()
        }
        check("the answer to the pause is used") {
            run(to: 3)
            talk.aheadReturned(.answer)
            run(to: 9) { !used.isEmpty }
        }
        check("the end comes before the answer") { run(to: 9) { talk.phase != .listening } }
        check("a request from Siri") {
            run(to: 2)
            talk.beginWorking(on: "play jazz")
        }
    }

    // MARK: without a head start

    func testSecondRecorderFails() {
        stage.cutsWork = false
        listen([1...2.5])
        run(to: 9) { !sent.isEmpty }
        XCTAssertEqual(stage.time, 2.5 + 0.85, accuracy: 0.11)
        XCTAssertTrue(ahead.isEmpty)
        XCTAssertEqual(words(sent.first), ["rest"], "the whole recording, as ever")
    }

    func testAnOlderDJ() {
        talk.maySendAhead = { false }
        listen([1...2.5])
        run(to: 9) { !sent.isEmpty }
        XCTAssertTrue(ahead.isEmpty)
        XCTAssertEqual(words(sent.first), ["rest"])
    }

    func testAutomaticEndSwitchedOff() {
        settings.autoStop = false
        listen([1...2.5])
        run(to: 6)
        XCTAssertTrue(ahead.isEmpty && sent.isEmpty)
        XCTAssertEqual(talk.phase, .listening)
        talk.finish()
        XCTAssertEqual(words(sent.first), ["rest"])
    }

    func testLevelStillMovesWhenYouSayWhenItEnds() {
        settings.autoStop = false
        listen([1...2, 5...7])
        run(to: 6)
        XCTAssertGreaterThan(talk.meter.strength, 0.5)
        XCTAssertTrue(talk.speaking)
    }

    // MARK: a tap, calling it off

    func testTapWhileStillSpeaking() {
        listen([1...2, 2.5...8])
        run(to: 2.45)
        run(to: 4)
        talk.finish()
        XCTAssertEqual(words(sent.first), ["part 1", "rest"])
    }

    func testTapRightAfterTheCut() {
        listen([1...2.5])
        run(to: 2.95)
        XCTAssertEqual(ahead.count, 1)
        talk.finish()
        XCTAssertEqual(talk.phase, .working)
        XCTAssertTrue(sent.isEmpty, "all of it is there already")
        talk.aheadReturned(.wait)
        XCTAssertEqual(words(sent.first), ["part 1"])
    }

    func testCalledOffAfterACut() throws {
        listen([1...2.5])
        run(to: 3)
        let ticket = try XCTUnwrap(ahead.first?.ticket)
        talk.cancel()
        XCTAssertEqual(forgotten, [ticket])
        XCTAssertEqual(talk.phase, .idle)
        XCTAssertFalse(stage.running)
        talk.aheadReturned(.answer)
        XCTAssertTrue(used.isEmpty && sent.isEmpty)
    }

    func testCalledOffBeforeAnythingWasSent() {
        listen([1...2.5])
        run(to: 2)
        talk.cancel()
        XCTAssertTrue(forgotten.isEmpty)
    }

    func testAnOldRequestIsNotForgottenLater() {
        listen([1...2.5])
        run(to: 3)
        talk.aheadReturned(.answer)
        run(to: 9) { !used.isEmpty }
        talk.answered(ok: true)
        talk.beginWorking(on: "play the next one")          // typed, or a button
        talk.cancel()
        XCTAssertTrue(forgotten.isEmpty)
    }

    func testARequestFromSiriEndsListening() {
        listen([1...2.5])
        run(to: 2)
        talk.beginWorking(on: "play jazz")
        XCTAssertFalse(stage.running)
        XCTAssertEqual(talk.phase, .working)
        XCTAssertEqual(talk.heard, "play jazz")
        run(to: 5)
        XCTAssertTrue(sent.isEmpty && ahead.isEmpty)
    }

    /// Asked again, but the microphone doesn't open: the screen must not stay.
    func testNoMicrophoneWhileTheDJWorks() {
        listen([1...2.5])
        run(to: 9) { talk.phase == .working }
        XCTAssertEqual(talk.phase, .working)
        stage.locked = true
        talk.begin()
        XCTAssertEqual(talk.phase, .idle)
        XCTAssertFalse(talk.showing)
        XCTAssertEqual(problems, ["The microphone isn't available"])
        XCTAssertEqual(events.last, "music normal")
    }

    func testNobodySpeaks() {
        listen([])
        run(to: 9) { talk.phase == .idle }
        XCTAssertEqual(stage.time, 6, accuracy: 0.2)
        XCTAssertEqual(problems, ["I didn't hear anything."])
        XCTAssertTrue(sent.isEmpty && forgotten.isEmpty)
    }

    func testLastWord() throws {
        listen([1...2.5])
        run(to: 9) { talk.phase != .listening }
        let ago = -(try XCTUnwrap(ahead.first?.lastWord)).timeIntervalSinceNow
        XCTAssertEqual(ago, 0.35, accuracy: 0.15)
    }
}

final class PauseTests: XCTestCase {
    func testEachPauseCountsOnce() {
        var d = EndOfSpeech(.long), at: [Double] = []
        for i in 1...160 {
            let t = Double(i) * 0.05
            let voice = [1.0...2.0, 2.2...3.0, 3.6...4.6].contains { $0.contains(t) }
            let before = d.pauses
            d.feed(voice ? -20 + 3 * Float(sin(t * 20)) : -50 + Float(sin(t * 31)), at: t)
            if d.pauses != before { at.append(t) }
        }
        XCTAssertEqual(at.count, 2, "\(at)")
        XCTAssertEqual(at[0], 3.35, accuracy: 0.11, "0.2 s is no pause")
        XCTAssertEqual(at[1], 4.95, accuracy: 0.11)
    }

    func testOneShortSoundIsNoSentence() {
        var d = EndOfSpeech()
        for i in 1...60 {
            let t = Double(i) * 0.05
            d.feed((1.0...1.2).contains(t) ? -20 : -50, at: t)
        }
        XCTAssertEqual(d.pauses, 0)
    }
}

/// The recorder's files without their padding.
final class SlimTests: XCTestCase {
    private func number(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (24 - 8 * $0)) } }
    private func atom(_ kind: String, _ body: [UInt8]) -> [UInt8] { number(8 + body.count) + Array(kind.utf8) + body }

    private func file(index: String = "stco", offsets: [Int], padding: Int = 24_000) -> [UInt8] {
        var table: [UInt8] = number(0)
        table += number(offsets.count)
        for o in offsets { table += number(o) }
        var places: [UInt8] = atom("stsz", [9, 9, 9, 9])
        places += atom(index, table)
        var head: [UInt8] = atom("mvhd", [UInt8](repeating: 1, count: 20))
        head += atom("trak", atom("mdia", atom("minf", atom("stbl", places))))
        var out: [UInt8] = atom("ftyp", Array("M4A test".utf8))
        out += atom("moov", head)
        out += atom("free", [UInt8](repeating: 0, count: padding))
        out += atom("mdat", Array("0123456789ABCDEF".utf8))
        return out
    }

    /// The offsets in the index.
    private func offsets(_ b: [UInt8]) -> [Int] {
        guard let at = Data(b).range(of: Data("stco".utf8))?.upperBound else { return [] }
        func read(_ p: Int) -> Int { b[p..<p + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (0..<read(at + 4)).map { read(at + 8 + 4 * $0) }
    }

    func testIndexStillPointsToTheSound() {
        let size = file(offsets: [0, 0]).count
        let whole = file(offsets: [size - 16, size - 6])
        let slim = [UInt8](M4A.slim(Data(whole)))
        XCTAssertEqual(slim.count, whole.count - 24_008)
        XCTAssertEqual(offsets(slim).map { slim[$0] }, [UInt8(ascii: "0"), UInt8(ascii: "A")])
        XCTAssertEqual(M4A.slim(Data(slim)), Data(slim), "nothing left to remove")
    }

    func testUnusualFilesStayAsTheyAre() {
        let size = file(offsets: [0]).count
        let odd: [[UInt8]] = [file(offsets: [3]), file(index: "co64", offsets: [size - 16]), Array(file(offsets: [size - 16]).dropLast(5)),
                              Array("not a file".utf8), []]
        for o in odd { XCTAssertEqual(M4A.slim(Data(o)), Data(o)) }
    }

    func testARealRecordingSoundsTheSame() throws {
        let dir = FileManager.default.temporaryDirectory, a = dir.appendingPathComponent("slim-a.m4a"), b = dir.appendingPathComponent("slim-b.m4a")
        try? FileManager.default.removeItem(at: a)
        try write(sine: 1.5, to: a)
        let data = try Data(contentsOf: a), slim = M4A.slim(data)
        try slim.write(to: b)
        print("m4a: \(data.count) bytes, without padding \(slim.count)")
        XCTAssertLessThanOrEqual(slim.count, data.count)
        XCTAssertEqual(try samples(a), try samples(b))
    }

    private func write(sine seconds: Double, to url: URL) throws {
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1])
        let n = AVAudioFrameCount(seconds * 16000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n))
        buffer.frameLength = n
        for i in 0..<Int(n) { buffer.floatChannelData![0][i] = 0.4 * sinf(Float(i) * 0.15) }
        try f.write(from: buffer)
    }

    private func samples(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}
