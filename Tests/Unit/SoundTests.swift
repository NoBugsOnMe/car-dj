import AVFoundation
import SwiftUI
import XCTest
@testable import CarDJ

/// The same "random" numbers in every run.
private struct Dice {
    var state: UInt64

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 33) / Double(1 << 31)
    }

    mutating func around(_ mean: Double, _ spread: Double) -> Double { mean + (next() + next() + next() - 1.5) * spread }
}

final class EndOfSpeechTests: XCTestCase {
    /// Levels as the recorder reports them: `parts` are (level, seconds); between them the voice sinks into the background.
    private func levels(_ parts: [(Double, Double)], noise: Double, seed: UInt64) -> [Float] {
        var dice = Dice(state: seed), out: [Float] = []
        for (level, seconds) in parts {
            for i in 0..<Int((seconds / 0.05).rounded()) {
                let background = pow(10, dice.around(noise, 2) / 10)
                // syllables
                let voice = level > -90 ? pow(10, (level + 5 * sin(Double(i) * 1.1) + dice.around(0, 3)) / 10) : 0
                out.append(Float(10 * log10(background + voice)))
            }
        }
        return out
    }

    /// When it ended, and how.
    private func run(_ levels: [Float], _ rule: EndOfSpeech.Rule = .normal) -> (Double, EndOfSpeech.State) {
        var d = EndOfSpeech(rule), t = 0.0
        for l in levels {
            t += 0.05
            let s = d.feed(l, at: t)
            if s == .finished || s == .silence { return (t, s) }
        }
        return (t, d.state)
    }

    func testEndsSoonAfterTheLastWord() {
        for noise in stride(from: -56.0, through: -34, by: 2) {
            for seed in 1...6 {
                let l = levels([(-99, 0.7), (-20, 1.6), (-99, 4)], noise: noise, seed: UInt64(seed))
                let (t, s) = run(l)
                XCTAssertEqual(s, .finished)
                XCTAssertGreaterThan(t, 2.9, "noise \(noise)")
                XCTAssertLessThan(t, 3.6, "noise \(noise)")
            }
        }
    }

    func testLivesWithPauses() {
        for noise in [-52.0, -44, -38] {
            for pause in [0.3, 0.45, 0.6] {
                let l = levels([(-99, 0.6), (-20, 1.2), (-99, pause), (-22, 1.1), (-99, 4)], noise: noise, seed: 3)
                let (t, s) = run(l)
                XCTAssertEqual(s, .finished)
                XCTAssertGreaterThan(t, 0.6 + 1.2 + pause + 1.1, "cut at a pause of \(pause) s, noise \(noise)")
            }
        }
    }

    func testThinkingAfterTheFirstWord() {
        let l = levels([(-99, 0.6), (-20, 0.4), (-99, 0.9), (-20, 1), (-99, 4)], noise: -50, seed: 5)
        XCTAssertGreaterThan(run(l).0, 2.9)
    }

    func testMusicDyingAwayIsNotSpeech() {
        // the song goes on in the car for a moment after it was muted, then nobody speaks for a second
        let l = levels([(-18, 0.35), (-99, 1.4), (-20, 1.5), (-99, 4)], noise: -50, seed: 9)
        let (t, s) = run(l)
        XCTAssertEqual(s, .finished)
        XCTAssertGreaterThan(t, 3.2)
    }

    func testNobodySpeaks() {
        let (t, s) = run(levels([(-99, 12)], noise: -40, seed: 2))
        XCTAssertEqual(s, .silence)
        XCTAssertEqual(t, 6, accuracy: 0.2)
    }

    func testMicrophoneStartsWithDigitalSilence() {
        let l = [Float](repeating: -160, count: 3) + levels([(-99, 0.8), (-20, 1.5), (-99, 4)], noise: -36, seed: 4)
        let (t, s) = run(l)
        XCTAssertEqual(s, .finished)
        XCTAssertGreaterThan(t, 2.4)
    }

    func testNeverLongerThanTheLimit() {
        let (t, s) = run(levels([(-99, 0.5), (-20, 20)], noise: -50, seed: 8))
        XCTAssertEqual(s, .finished)
        XCTAssertEqual(t, 12, accuracy: 0.1)
    }

    func testLongPauseSetting() {
        let l = levels([(-99, 0.6), (-20, 1.2), (-99, 1.1), (-20, 1), (-99, 4)], noise: -50, seed: 6)
        XCTAssertLessThan(run(l).0, 2.9)
        XCTAssertGreaterThan(run(l, .long).0, 3.9)
    }
}

final class LoudnessTests: XCTestCase {
    private func sine(_ amplitude: Float, _ n: Int = 4096) -> [Float] { (0..<n).map { amplitude * sinf(Float($0) * 0.13) } }

    /// Plays `samples` through the gain in blocks, as the audio thread does.
    private func play(_ samples: [Float], dB: Double, block: Int = 512) -> [Float] {
        var out = samples, l = Loudness(target: Loudness.factor(dB))
        for at in stride(from: 0, to: out.count, by: block) {
            let n = min(block, out.count - at)
            out.withUnsafeMutableBufferPointer { b in
                let p = b.baseAddress! + at
                let peak = (0..<n).map { abs(p[$0]) }.max() ?? 0
                let from = l.current, to = l.next(peak: peak, seconds: Float(n) / 44100)
                Loudness.apply(p, frames: n, channels: 1, from: from, to: to)
                l.settle(to)
            }
        }
        return out
    }

    func testQuieter() {
        let out = play(sine(0.8), dB: -6)
        XCTAssertEqual(out.map(abs).max()!, 0.8 * 0.501, accuracy: 0.005)
    }

    func testLouder() {
        let out = play(sine(0.2), dB: 6)
        XCTAssertEqual(out.map(abs).max()!, 0.2 * 1.995, accuracy: 0.005)
    }

    func testNeverOverTheTop() {
        // quiet, then suddenly at full scale, asked to be 6 dB louder
        let out = play(sine(0.1) + sine(1.0) + sine(0.1), dB: 6)
        XCTAssertLessThanOrEqual(out.map(abs).max()!, 1.0)
        let loud = out[4300..<8100].map(abs).max()!
        XCTAssertLessThanOrEqual(loud, 0.98)
        // and no flat tops: the loud part is still the same sine
        let clipped = out[4300..<8100].filter { abs($0) > 0.969 }.count
        XCTAssertLessThan(clipped, 400)
    }

    func testComesBackAfterAPeak() {
        let out = play(sine(1.0, 512) + sine(0.2, 60000), dB: 5)
        XCTAssertEqual(out.suffix(2000).map(abs).max()!, 0.2 * 1.778, accuracy: 0.02)
    }

    func testFactorsAreSane() {
        XCTAssertEqual(Loudness.factor(0), 1)
        XCTAssertEqual(Loudness.factor(.nan), 1)
        XCTAssertLessThan(Loudness.factor(60), 2.6)
    }
}

final class PaletteTests: XCTestCase {
    private func picture(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] { (0..<576).flatMap { _ in [r, g, b, 255] } }

    private func hue(_ c: UIColor) -> (CGFloat, CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s)
    }

    func testTakesTheHueOfTheCover() {
        let blue = hue(UIColor(Palette.from(rgba: picture(20, 60, 220)).bright))
        XCTAssertEqual(blue.0, 0.63, accuracy: 0.04)
        XCTAssertGreaterThan(blue.1, 0.4)
        // red sits on both ends of the scale
        let red = hue(UIColor(Palette.from(rgba: picture(220, 10, 25) + picture(220, 30, 10)).bright))
        XCTAssertTrue(red.0 < 0.05 || red.0 > 0.95, "\(red.0)")
    }

    func testGreyStaysGrey() {
        XCTAssertLessThan(hue(UIColor(Palette.from(rgba: picture(120, 121, 119)).bright)).1, 0.05)
    }
}

final class SongStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("songs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // five songs of 100 kB, a the oldest
        var index: [String: SongStore.Entry] = [:]
        for (i, id) in ["a", "b", "c", "d"].enumerated() {
            try Data(count: 100_000).write(to: dir.appendingPathComponent(id + ".aac"))
            index[id] = SongStore.Entry(track: Track(id: id, title: "Song \(id)", kind: id == "d" ? .mix : .song), bytes: 100_000,
                                        used: Date(timeIntervalSince1970: Double(i) * 1000))
        }
        try Data(count: 100_000).write(to: dir.appendingPathComponent("old.aac"))      // from version 1: no details
        try JSONEncoder().encode(index).write(to: dir.appendingPathComponent("index.json"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testFindsWhatIsThere() async {
        let s = SongStore(folder: dir)
        let saved = await s.saved().map(\.id), usage = await s.usage
        XCTAssertEqual(saved, ["c", "b", "a", "d"], "songs first, last heard first; nothing without a title")
        XCTAssertEqual(usage, .init(songs: 5, bytes: 500_000))
        XCTAssertNotNil(s.localURL("a"))
        XCTAssertNil(s.localURL("zzz"))
    }

    func testOldestMakeRoom() async {
        let s = SongStore(folder: dir)
        await s.fetch([], keep: ["a"])          // a is in the queue
        await s.touch(Track(id: "b", title: "Song b"))
        await s.setLimit(300_000)
        XCTAssertNotNil(s.localURL("a"), "still needed")
        XCTAssertNotNil(s.localURL("b"), "just heard")
        XCTAssertNil(s.localURL("c"))
        let bytes = await s.usage.bytes
        XCTAssertLessThanOrEqual(bytes, 300_000)
    }

    func testRemoveAll() async {
        let s = SongStore(folder: dir)
        await s.removeAll()
        let usage = await s.usage
        XCTAssertEqual(usage.songs, 0)
        XCTAssertNil(s.localURL("a"))
    }
}

final class ToneTests: XCTestCase {
    @MainActor func testTonesArePlayable() throws {
        for tone in Tones.Tone.allCases {
            let p = try AVAudioPlayer(data: Tones.wav(tone))
            XCTAssertGreaterThan(p.duration, 0.1)
            XCTAssertLessThan(p.duration, 0.4)
        }
    }
}
