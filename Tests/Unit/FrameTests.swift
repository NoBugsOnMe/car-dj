import XCTest
@testable import CarDJ

/// Taking an AAC stream apart, and putting it together again after a break.
final class FrameTests: XCTestCase {
    /// A frame as ffmpeg makes them: 44.1 kHz, stereo. `i` decides its size and what is in it.
    private func frame(_ i: Int) -> [UInt8] {
        let size = 40 + i * 37 % 300
        let header: [UInt8] = [0xFF, 0xF1, 0x50, 0x80 | UInt8(size >> 11), UInt8(size >> 3 & 0xFF), UInt8(size & 7) << 5 | 0x1F, 0xFC]
        return header + [UInt8](repeating: UInt8(i % 200), count: size - 7)
    }

    private func stream(_ frames: Range<Int>) -> Data { Data(frames.flatMap(frame)) }

    func testAnyPiecesGiveTheSameFrames() {
        let whole = stream(0..<120)
        for size in [1, 6, 7, 100, 1000, 100_000] {
            var f = ADTSFrames(), out = Data()
            for at in stride(from: 0, to: whole.count, by: size) { out += f.take(whole.subdata(in: at..<min(whole.count, at + size))) }
            XCTAssertEqual(out, whole, "pieces of \(size)")
            XCTAssertEqual(f.count, 120)
            XCTAssertEqual(f.seconds, 120 * 1024 / 44100, accuracy: 0.0001)
        }
    }

    func testHalfAFrameIsHeldBack() {
        var f = ADTSFrames()
        let whole = stream(0..<3)
        XCTAssertEqual(f.take(whole.dropLast(5)), stream(0..<2))
        XCTAssertEqual(f.count, 2)
    }

    func testGarbageIsSkipped() {
        var f = ADTSFrames()
        XCTAssertEqual(f.take(Data([1, 2, 0xFF, 0]) + stream(0..<4)), stream(0..<4))
    }

    /// The connection breaks after 100.4 frames; the new stream begins a little earlier.
    func testGoesOnWhereItBroke() {
        var f = ADTSFrames()
        var out = f.take(stream(0..<101).dropLast(20))
        XCTAssertEqual(f.count, 100)
        let overlap = 14
        f.continueStream(droppingSeconds: Double(overlap) * 1024 / 44100)
        out += f.take(stream((100 - overlap)..<150))
        XCTAssertEqual(out, stream(0..<150))
        XCTAssertEqual(f.count, 150)
    }

    func testSilenceIsMadeOfFrames() {
        var f = ADTSFrames()
        _ = f.take(stream(0..<2))
        let silence = f.silence(from: 0, count: 160)
        var g = ADTSFrames()
        XCTAssertEqual(g.take(silence), silence)
        XCTAssertEqual(g.count, 10)
        XCTAssertEqual(f.silence(from: 0, count: 70) + f.silence(from: 70, count: 90), silence, "in any pieces")
        XCTAssertEqual(f.silence(from: 0, count: 130_000).suffix(100_000), f.silence(from: 30_000, count: 100_000), "and a lot of it")
    }
}
