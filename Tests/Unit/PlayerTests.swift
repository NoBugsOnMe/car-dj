import AVFoundation
import XCTest
@testable import CarDJ

/// Plays real sound.
@MainActor
class SoundCase: XCTestCase {
    fileprivate var player: Player!
    fileprivate var settings: Settings!

    fileprivate func makePlayer(_ environment: [String: String]) throws {
        settings = Settings(defaults: UserDefaults(suiteName: "player-tests-" + UUID().uuidString)!, environment: environment)
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        player = Player(settings: settings, connection: Connection(settings: settings))
    }

    fileprivate func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return done()
    }

    fileprivate func plays(from seconds: Double, within: Double = 12) async -> Bool {
        await wait(within) { player.status == .playing && player.clock.elapsed > seconds && player.clock.elapsed < seconds + 8 }
    }

    /// Something comes by at the loudness control, which also feeds the visualizer.
    fileprivate func passesTheTap() async -> Bool { await wait(2) { (AudioTap.shared.levels().max() ?? 0) > 0.2 } }

    fileprivate var now: String { "\(player.status) at \(player.clock.elapsed), number \(player.queue.index)" }
}

/// From files on the phone.
final class FileTests: SoundCase {
    private var files: [URL] = []

    override func setUp() async throws { try makePlayer(["CARDJ_TEST": "1"]) }

    override func tearDown() async throws {
        player.stop()
        files.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// A saved song with a chord in it.
    private func song(start: Double? = nil, seconds: Int = 30) throws -> Track {
        let t = Track(id: "test-" + UUID().uuidString, title: "Chord", duration: Double(seconds), gain: -6, start: start)
        let url = player.songs.dir.appendingPathComponent(t.id + ".aac")
        files.append(url)
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2])
        let n = AVAudioFrameCount(seconds * 44100), buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n))
        buffer.frameLength = n
        for i in 0..<Int(n) {
            let x = 0.2 * (sinf(Float(i) * 0.02) + sinf(Float(i) * 0.09) + sinf(Float(i) * 0.4))
            buffer.floatChannelData![0][i] = x
            buffer.floatChannelData![1][i] = x
        }
        try f.write(from: buffer)
        return t
    }

    /// The first song after a request has to be made as loud as the others, too.
    func testLoudnessFromTheFirstSongOn() async throws {
        let songs = [try song(), try song(start: 2)]
        for round in 0..<6 {
            let t = songs[round % 2]
            player.start([t])
            let started = await plays(from: (t.start ?? 0) + 0.3), heard = await passesTheTap()
            XCTAssertTrue(started, "round \(round): \(now)")
            XCTAssertTrue(heard, "round \(round): the sound doesn't pass the tap")
        }
    }

    func testPauseWhileLoading() async throws {
        player.start([try song()])
        XCTAssertEqual(player.status, .loading)
        player.pause()
        XCTAssertEqual(player.status, .paused)
        let wrong = await wait(1.5) { player.status != .paused || player.clock.elapsed > 0.1 }
        XCTAssertFalse(wrong, "it started although it was paused: \(now)")
        player.play()
        let started = await plays(from: 0.1)
        XCTAssertTrue(started, now)
    }

    func testNextIsThereAtOnce() async throws {
        player.start([try song(), try song(), try song()])
        let started = await plays(from: 1.5)
        XCTAssertTrue(started, now)
        let pressed = Date()
        player.next()
        XCTAssertEqual(player.queue.index, 1)
        let goesOn = await wait(5) { player.status == .playing && player.clock.elapsed > 0.05 && player.clock.elapsed < 1.4 }
        print("the next song played after \(Date().timeIntervalSince(pressed)) s")
        XCTAssertTrue(goesOn, now)
        let heard = await passesTheTap()
        XCTAssertTrue(heard, "the sound of the second song doesn't pass the tap")
    }

    /// "Two more songs, then stop": the DJ has nothing more to add.
    func testStopsAtTheEnd() async throws {
        var asked = 0
        player.onQueueLow = { asked += 1 }
        player.start([try song(seconds: 2), try song(seconds: 2)])
        let second = await wait(12) { player.queue.index == 1 && player.status == .playing }
        XCTAssertTrue(second, now)
        let ended = await wait(8) { player.status == .paused }
        XCTAssertTrue(ended, now)
        let before = asked, moved = await wait(2) { player.status != .paused }
        XCTAssertFalse(moved, "it stays quiet: \(now)")
        XCTAssertEqual(asked, before, "and doesn't keep asking")
        XCTAssertLessThan(asked, 5)
        // unless more songs come after all
        player.append([try song()])
        let goesOn = await wait(8) { player.queue.index == 2 && player.status == .playing }
        XCTAssertTrue(goesOn, now)
    }

    /// The microphone changes the audio session twice at every request; the music has to survive that.
    func testMusicGoesOnAfterListening() async throws {
        let session = AudioSession(settings: settings)
        session.onSwitch = { [weak self] in self?.player.keepGoing { session.isWhereItWas } }
        player.start([try song()])
        let started = await plays(from: 0.3)
        XCTAssertTrue(started, now)
        for _ in 1...2 {
            try session.listen()
            _ = await wait(0.7) { false }
            session.rest()
            _ = await wait(0.7) { false }
        }
        let at = player.clock.elapsed, goesOn = await wait(5) { player.status == .playing && player.clock.elapsed > at + 0.6 }
        XCTAssertTrue(goesOn, "\(now), was at \(at)")
        player.pause()
        try session.listen()
        session.rest()
        let wrong = await wait(1.5) { player.status == .playing }
        XCTAssertFalse(wrong, "but nobody wants to hear music that was paused")
    }

    func testVolume() throws {
        XCTAssertEqual(player.setVolume(to: 0.5), 50)
        XCTAssertEqual(player.changeVolume(by: 0.2), 70)
        XCTAssertEqual(player.changeVolume(by: -5), 10)
        XCTAssertEqual(player.setVolume(to: 0), 0)
        XCTAssertEqual(player.changeVolume(by: 0.2), 20)
    }

    func testStartsWhereItShould() async throws {
        player.start([try song()], startAt: 12)
        let started = await plays(from: 12.2)
        XCTAssertTrue(started, now)
        player.skip(by: 10)
        let skipped = await plays(from: 22.2)
        XCTAssertTrue(skipped, now)
        player.pause()
        let paused = await wait(3) { player.status == .paused }
        XCTAssertTrue(paused, now)
    }
}

/// From the stand-in for Navidrome (mock/server.py), whose streams are like Navidrome's converted ones: no length, no moving around.
final class StreamTests: SoundCase {
    override func setUp() async throws {
        try makePlayer(["CARDJ_ND_URL": "http://127.0.0.1:4533", "CARDJ_USER": "listener", "CARDJ_PASSWORD": "secret",
                        "CARDJ_DJ_URL": "http://127.0.0.1:8095", "CARDJ_TOKEN": "mock-token"])
        let s = Settings(defaults: UserDefaults(suiteName: "stream-tests")!, environment: ["CARDJ_ND_URL": "http://127.0.0.1:4533", "CARDJ_USER": "listener",
                                                                                            "CARDJ_PASSWORD": "secret"])
        guard (try? await Subsonic(settings: s).ping()) != nil else { throw XCTSkip("mock/server.py isn't running") }
    }

    override func tearDown() async throws { player.stop() }

    private func tracks(_ n: Int, _ name: String = "stream", start: Double? = nil, kind: Track.Kind = .song) -> [Track] {
        (1...n).map { Track(id: "\(name)-\(UUID().uuidString)", title: "Number \($0)", duration: 400, kind: kind, gain: -3, start: start) }
    }

    func testJumpingInABook() async {
        player.start(tracks(3, kind: .spoken), index: 1, startAt: 154, long: true)
        let started = await plays(from: 154.3), heard = await passesTheTap()
        XCTAssertTrue(started, now)
        XCTAssertTrue(heard, "the sound of the first stream doesn't pass the tap")
        player.skip(by: 30)
        player.skip(by: 30)
        let forward = await plays(from: 214.5)
        XCTAssertTrue(forward, now)
        XCTAssertEqual(player.queue.index, 1, "still the same chapter")
        player.skip(by: -60)
        let back = await plays(from: 154.5)
        XCTAssertTrue(back, now)
        XCTAssertEqual(player.queue.index, 1)
    }

    func testSongsOneAfterTheOther() async {
        var steps: (data: Date?, ready: Date?, playing: Date?)?
        player.onSound = { [weak p = player] in steps = p?.steps }
        let asked = Date()
        player.start(tracks(3, start: 4.4))
        let started = await plays(from: 4.2), heard = await passesTheTap()
        if let s = steps, let data = s.data, let ready = s.ready, let playing = s.playing {
            print("first sound: data after \(data.timeIntervalSince(asked)) s, ready \(ready.timeIntervalSince(asked)) s, playing \(playing.timeIntervalSince(asked)) s")
            XCTAssertLessThanOrEqual(data, ready)
            XCTAssertLessThanOrEqual(ready, playing.addingTimeInterval(0.05))
        } else {
            XCTFail("a step is missing on the way to the first sound: \(String(describing: steps))")
        }
        XCTAssertTrue(started, "the silence at the beginning is skipped: \(now)")
        XCTAssertTrue(heard)
        _ = await wait(1.5) { false }
        player.next()
        let second = await plays(from: 4.2), heardToo = await passesTheTap()
        XCTAssertTrue(second, now)
        XCTAssertTrue(heardToo)
        XCTAssertEqual(player.queue.index, 1)
    }

    /// The next song comes from the phone as soon as it is there, so that a dead zone between two songs isn't heard.
    func testNextSongFromThePhone() async {
        player.start(tracks(2))
        let started = await plays(from: 0.1)
        XCTAssertTrue(started, now)
        let saved = await wait(20) { player.nextIsSaved }
        XCTAssertTrue(saved, "still the stream")
        XCTAssertEqual(player.status, .playing, "and the current song doesn't notice")
        player.next()
        let goesOn = await wait(8) { player.queue.index == 1 && player.status == .playing && player.clock.elapsed > 0.1 }, heard = await passesTheTap()
        XCTAssertTrue(goesOn, now)
        XCTAssertTrue(heard)
    }

    /// The connection breaks in the middle of a song: it goes on from there, not with the next one.
    func testAStreamThatBreaksOff() async {
        player.start(tracks(2, "short"))
        let survived = await wait(30) { player.clock.elapsed > 10 && player.status == .playing }
        XCTAssertTrue(survived, now)
        XCTAssertEqual(player.queue.index, 0, "still the same song")
        XCTAssertTrue(player.feedWorks, "AVPlayer takes what the feed gives it")
    }

    /// A song that was streamed completely stays on the phone.
    func testAHeardSongIsKept() async {
        let song = tracks(1)[0]
        player.start([song])
        let started = await plays(from: 0.1)
        XCTAssertTrue(started, now)
        let kept = await wait(15) { player.songs.localURL(song.id) != nil }
        XCTAssertTrue(kept)
        XCTAssertEqual(player.status, .playing)
        player.seek(to: 200)            // far into it: from the file now
        let jumped = await plays(from: 200.2)
        XCTAssertTrue(jumped, now)
    }
}
