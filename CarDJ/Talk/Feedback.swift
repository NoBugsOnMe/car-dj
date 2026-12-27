import AVFoundation
import UIKit

/// The short sounds around a request, made here instead of shipped as files. They play through the car like the music, so
/// the driver knows without looking when to speak and when the DJ got it.
@MainActor
final class Tones {
    enum Tone: CaseIterable { case listen, done, problem }

    private var players: [Tone: AVAudioPlayer] = [:]

    func play(_ tone: Tone) {
        if players[tone] == nil {
            players[tone] = try? AVAudioPlayer(data: Self.wav(tone))
            players[tone]?.prepareToPlay()
        }
        players[tone]?.currentTime = 0
        players[tone]?.play()
    }

    func discard() { players.removeAll() }

    /// Notes as (hertz, seconds). Quiet, soft edges.
    private static func notes(_ tone: Tone) -> [(Double, Double)] {
        switch tone {
        case .listen: return [(784, 0.045), (1175, 0.06)]
        case .done: return [(1175, 0.045), (784, 0.06)]
        case .problem: return [(392, 0.09), (0, 0.04), (330, 0.14)]
        }
    }

    static func wav(_ tone: Tone) -> Data {
        let rate = 44100.0
        var samples: [Int16] = []
        for (hz, seconds) in notes(tone) {
            let n = Int(seconds * rate)
            for i in 0..<n {
                let t = Double(i) / rate, edge = min(1, min(Double(i), Double(n - i)) / (0.012 * rate))
                let wave = sin(2 * .pi * hz * t) + 0.25 * sin(4 * .pi * hz * t)
                samples.append(Int16(wave * edge * 0.16 * 32767))
            }
        }
        samples += [Int16](repeating: 0, count: Int(0.05 * rate))
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); u32(36 + samples.count * 2); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(Int(rate)); u32(Int(rate) * 2); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(samples.count * 2)
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

@MainActor
enum Haptics {
    static func listen(_ settings: Settings) {
        if settings.haptics { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
    }

    static func done(_ settings: Settings) {
        if settings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    static func problem(_ settings: Settings) {
        if settings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    }

    static func tap(_ settings: Settings) {
        if settings.haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }
}
