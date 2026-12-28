import AVFoundation
import XCTest
@testable import CarDJ

final class QueueTests: XCTestCase {
    private func songs(_ ids: String) -> [Track] { ids.map { Track(id: String($0), title: "Song \($0)") } }
    private func text(_ q: PlayQueue) -> String { q.ids.joined() }

    func testStartAndMove() {
        var q = PlayQueue(songs("abcd"), at: 1)
        XCTAssertEqual(q.current?.track.id, "b")
        XCTAssertEqual(q.next?.track.id, "c")
        XCTAssertEqual(q.played.map(\.track.id), ["a"])
        XCTAssertTrue(q.advance(to: q.entries[2].id))
        XCTAssertEqual(q.index, 2)
        XCTAssertFalse(q.advance(to: q.entries[2].id), "already there")
        XCTAssertFalse(q.go(to: 9))
        XCTAssertEqual(PlayQueue([], at: 3).index, -1)
        XCTAssertEqual(PlayQueue(songs("ab"), at: 7).index, 1)
    }

    func testNewUpcomingKeepsWhatWasPlayed() {
        var q = PlayQueue(songs("abcd"), at: 1)
        let now = q.current?.id
        q.replaceUpcoming(songs("xy"))
        XCTAssertEqual(text(q), "abxy")
        XCTAssertEqual(q.current?.id, now)
        var empty = PlayQueue()
        empty.replaceUpcoming(songs("xy"))
        XCTAssertEqual(empty.current?.track.id, "x")
    }

    func testAppendSkipsSongsAlreadyThere() {
        var q = PlayQueue(songs("abc"))
        q.append(songs("bcde"))
        XCTAssertEqual(text(q), "abcde")
        var empty = PlayQueue()
        empty.append(songs("a"))
        XCTAssertEqual(empty.index, 0)
    }

    func testSameSongTwice() {
        var q = PlayQueue(songs("aba"))
        XCTAssertTrue(q.advance(to: q.entries[2].id))
        XCTAssertEqual(q.index, 2, "the second time, not the first")
    }

    func testReorder() {
        var q = PlayQueue(songs("abcdef"), at: 1)       // next up: c d e f
        q.moveUpcoming(from: [0], to: 3)                  // c behind e, as List reports it
        XCTAssertEqual(text(q), "abdecf")
        q.moveUpcoming(from: [3], to: 0)                  // f to the front
        XCTAssertEqual(text(q), "abfdec")
        q.moveUpcoming(from: [0, 2], to: 4)
        XCTAssertEqual(text(q), "abdcfe")
        q.moveUpcoming(from: [9], to: 0)
        XCTAssertEqual(text(q), "abdcfe")
        XCTAssertEqual(q.current?.track.id, "b")
    }

    func testRemove() {
        var q = PlayQueue(songs("abcd"), at: 2)
        q.remove([q.entries[0].id, q.entries[3].id, q.entries[2].id])
        XCTAssertEqual(text(q), "bc", "the song that is on stays")
        XCTAssertEqual(q.current?.track.id, "c")
        q.insertNext(songs("xy"))
        XCTAssertEqual(text(q), "bcxy")
        q.removeUpcoming()
        XCTAssertEqual(text(q), "bc")
    }

    func testShuffleKeepsTheSongs() {
        var q = PlayQueue(songs("abcdefghij"), at: 3)
        q.shuffleUpcoming()
        XCTAssertEqual(q.current?.track.id, "d")
        XCTAssertTrue(text(q).hasPrefix("abcd"))
        XCTAssertEqual(q.ids.sorted().joined(), "abcdefghij")
    }

    func testDetailsArriveLater() {
        var q = PlayQueue([Track(id: "a"), Track(id: "b")])
        q.update("b") { $0.title = "B"; $0.liked = true }
        XCTAssertEqual(q.entries[1].track.title, "B")
        XCTAssertFalse(q.entries[0].track.known)
    }

    func testSurvivesSaving() throws {
        let q = PlayQueue(songs("abc"), at: 1)
        XCTAssertEqual(try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q)), q)
    }
}

@MainActor
final class NextTests: XCTestCase {
    private func player(_ tracks: [Track], long: Bool) -> Player {
        // no address: nothing is loaded, only the queue moves
        let s = Settings(defaults: UserDefaults(suiteName: "next-tests-" + UUID().uuidString)!, environment: ["CARDJ_TEST": "1"])
        let p = Player(settings: s, connection: Connection(settings: s))
        p.start(tracks, long: long)
        return p
    }

    func testAfterAMixComesAnother() {
        let p = player([Track(id: "a", title: "A mix", duration: 4000, kind: .mix)], long: true)
        var asked = 0
        p.onAnotherMix = { asked += 1 }
        p.next()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(p.current?.id, "a", "until the answer is there")
    }

    func testAfterTheLastChapterComesNothing() {
        let p = player([Track(id: "a", title: "1", kind: .spoken), Track(id: "b", title: "2", kind: .spoken)], long: true)
        var asked = 0
        p.onAnotherMix = { asked += 1 }
        p.onQueueLow = { asked += 1 }
        p.next()
        XCTAssertEqual(p.current?.id, "b")
        p.next()
        XCTAssertEqual(p.current?.id, "b")
        XCTAssertEqual(asked, 0)
    }

    func testMoreSongsAreFetchedAtTheEnd() {
        let p = player([Track(id: "a", title: "1")], long: false)
        var low = 0
        p.onQueueLow = { low += 1 }
        p.next()
        XCTAssertEqual(low, 1)
        p.append([Track(id: "b", title: "2")])
        XCTAssertEqual(p.current?.id, "b", "goes on by itself")
    }
}

/// Plays real sound from files on the phone.
@MainActor
final class PlayerTests: XCTestCase {
    private var player: Player!
    private var files: [URL] = []

    override func setUp() async throws {
        let s = Settings(defaults: UserDefaults(suiteName: "player-tests-" + UUID().uuidString)!, environment: ["CARDJ_TEST": "1"])
        player = Player(settings: s, connection: Connection(settings: s))
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
        try AVAudioSession.sharedInstance().setActive(true)
    }

    override func tearDown() async throws {
        player.stop()
        files.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// A saved song with a chord in it.
    private func song(gain: Double = -6, start: Double? = nil) throws -> Track {
        let t = Track(id: "test-" + UUID().uuidString, title: "Chord", duration: 30, gain: gain, start: start)
        let url = player.songs.dir.appendingPathComponent(t.id + ".aac")
        files.append(url)
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2])
        let n = AVAudioFrameCount(30 * 44100), buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n))
        buffer.frameLength = n
        for i in 0..<Int(n) {
            let x = 0.2 * (sinf(Float(i) * 0.02) + sinf(Float(i) * 0.09) + sinf(Float(i) * 0.4))
            buffer.floatChannelData![0][i] = x
            buffer.floatChannelData![1][i] = x
        }
        try f.write(from: buffer)
        return t
    }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return done()
    }

    private var level: Float { AudioTap.shared.levels().max() ?? 0 }

    /// The first song after a request has to be made as loud as the others, too. The visualizer shows whether its sound comes by.
    func testLoudnessFromTheFirstSongOn() async throws {
        let songs = [try song(), try song(start: 2)]
        for round in 0..<6 {
            let t = songs[round % 2]
            player.start([t])
            let plays = await wait(10) { player.clock.elapsed > (t.start ?? 0) + 0.4 && player.status == .playing }
            XCTAssertTrue(plays, "round \(round): \(player.status) at \(player.clock.elapsed)")
            XCTAssertGreaterThan(level, 0.3, "round \(round): the sound doesn't pass the tap")
        }
    }

    func testNextIsThereAtOnce() async throws {
        player.start([try song(), try song(), try song()])
        let plays = await wait(10) { player.status == .playing && player.clock.elapsed > 1.5 }
        XCTAssertTrue(plays)
        let second = player.queue.next?.id, pressed = Date()
        player.next()
        XCTAssertEqual(player.queue.current?.id, second)
        let goesOn = await wait(5) { player.status == .playing && player.clock.elapsed > 0.05 && player.clock.elapsed < 1.4 }
        print("the next song played after \(Date().timeIntervalSince(pressed)) s")
        XCTAssertTrue(goesOn)
        XCTAssertEqual(player.queue.index, 1)
        let rings = await wait(2) { level > 0.3 }
        XCTAssertTrue(rings, "the sound of the second song doesn't pass the tap")
    }

    func testStartsWhereItShould() async throws {
        player.start([try song()], startAt: 12)
        let plays = await wait(10) { player.status == .playing && player.clock.elapsed > 12.2 }
        XCTAssertTrue(plays, "\(player.status) at \(player.clock.elapsed)")
        XCTAssertLessThan(player.clock.elapsed, 14)
        player.skip(by: 10)
        let skipped = await wait(5) { player.clock.elapsed > 22.2 && player.status == .playing }
        XCTAssertTrue(skipped, "\(player.status) at \(player.clock.elapsed)")
        player.pause()
        let paused = await wait(3) { player.status == .paused }
        XCTAssertTrue(paused)
    }
}
