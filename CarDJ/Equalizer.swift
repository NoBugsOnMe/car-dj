import AVFoundation
import MediaToolbox
import os

/// A three-band EQ (bass low-shelf 100 Hz, mid peak 1 kHz, treble high-shelf 8 kHz, ±9 dB) applied to
/// each AVPlayerItem through an MTAudioProcessingTap, so it works for streamed and downloaded songs alike.
final class Equalizer {
    static let shared = Equalizer()

    struct Gains: Equatable {
        var bass: Float = 0
        var mid: Float = 0
        var treble: Float = 0
        var isFlat: Bool { bass == 0 && mid == 0 && treble == 0 }
    }

    static let presets: [(name: String, gains: Gains)] = [
        ("Flat", Gains()),
        ("Car", Gains(bass: 4, mid: -1, treble: 3)),
        ("Bass boost", Gains(bass: 7, mid: 0, treble: 1)),
        ("Vocals", Gains(bass: -2, mid: 4, treble: 2)),
        ("Bright", Gains(bass: 0, mid: 0, treble: 5)),
        ("Late night", Gains(bass: 3, mid: -2, treble: -3)),
    ]

    /// Filter coefficients for one sample rate, swapped in whole when the gains change.
    fileprivate final class Coeffs {
        let bands: [[Float]]      // per band: b0, b1, b2, a1, a2 (normalised by a0)
        let preamp: Float
        let flat: Bool
        let sampleRate: Double

        init(_ g: Gains, sampleRate: Double) {
            self.sampleRate = sampleRate
            flat = g.isFlat
            bands = [Coeffs.shelf(low: true, f: 100, db: g.bass, sr: sampleRate),
                     Coeffs.peak(f: 1000, q: 0.9, db: g.mid, sr: sampleRate),
                     Coeffs.shelf(low: false, f: 8000, db: g.treble, sr: sampleRate)]
            // headroom: boosts would clip a song that is already loud
            preamp = powf(10, -max(0, max(g.bass, g.mid, g.treble)) * 0.7 / 20)
        }

        // RBJ Audio EQ Cookbook biquads
        static func shelf(low: Bool, f: Double, db: Float, sr: Double) -> [Float] {
            let a = pow(10, Double(db) / 40), w = 2 * Double.pi * f / sr
            let cs = cos(w), sn = sin(w), alpha = sn / 2 * sqrt(2.0), sa = 2 * sqrt(a) * alpha
            let b0, b1, b2, a0, a1, a2: Double
            if low {
                b0 = a * ((a + 1) - (a - 1) * cs + sa); b1 = 2 * a * ((a - 1) - (a + 1) * cs)
                b2 = a * ((a + 1) - (a - 1) * cs - sa); a0 = (a + 1) + (a - 1) * cs + sa
                a1 = -2 * ((a - 1) + (a + 1) * cs); a2 = (a + 1) + (a - 1) * cs - sa
            } else {
                b0 = a * ((a + 1) + (a - 1) * cs + sa); b1 = -2 * a * ((a - 1) + (a + 1) * cs)
                b2 = a * ((a + 1) + (a - 1) * cs - sa); a0 = (a + 1) - (a - 1) * cs + sa
                a1 = 2 * ((a - 1) - (a + 1) * cs); a2 = (a + 1) - (a - 1) * cs - sa
            }
            return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0].map(Float.init)
        }

        static func peak(f: Double, q: Double, db: Float, sr: Double) -> [Float] {
            let a = pow(10, Double(db) / 40), w = 2 * Double.pi * f / sr, alpha = sin(w) / (2 * q)
            let b0 = 1 + alpha * a, b1 = -2 * cos(w), b2 = 1 - alpha * a
            let a0 = 1 + alpha / a, a1 = -2 * cos(w), a2 = 1 - alpha / a
            return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0].map(Float.init)
        }
    }

    private(set) var gains = Gains()
    private let current = OSAllocatedUnfairLock<Coeffs?>(initialState: nil)
    private var sampleRate: Double = 44100

    func set(_ g: Gains) {
        gains = g
        let sr = sampleRate
        current.withLock { $0 = Coeffs(g, sampleRate: sr) }
    }

    fileprivate func coeffs(for sr: Double) -> Coeffs {
        if let c = current.withLock({ $0 }), c.sampleRate == sr { return c }
        sampleRate = sr
        let c = Coeffs(gains, sampleRate: sr)
        current.withLock { $0 = c }
        return c
    }

    /// An audio mix carrying a fresh EQ tap for one item's audio track.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        let state = TapState(eq: self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(state).toOpaque()),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: nil, process: tapProcess)
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                         kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let t = tap else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = t
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

/// Per-item filter memory (one tap per AVPlayerItem).
private final class TapState {
    let eq: Equalizer
    var sampleRate: Double = 44100
    var nonInterleaved = true
    var isFloat = true
    // [channel][band] -> x1, x2, y1, y2
    var mem = [[[Float]]](repeating: [[Float]](repeating: [0, 0, 0, 0], count: 3), count: 2)
    init(eq: Equalizer) { self.eq = eq }
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let s = Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let f = format.pointee
    s.sampleRate = f.mSampleRate
    s.nonInterleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    s.isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
    let ch = max(1, Int(f.mChannelsPerFrame))
    s.mem = [[[Float]]](repeating: [[Float]](repeating: [0, 0, 0, 0], count: 3), count: ch)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let s = Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let c = s.eq.coeffs(for: s.sampleRate)
    guard !c.flat, s.isFloat else { return }
    let abl = UnsafeMutableAudioBufferListPointer(bufferList)
    let n = Int(framesOut.pointee)
    for (bi, buf) in abl.enumerated() {
        guard let data = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
        let chans = s.nonInterleaved ? 1 : Int(buf.mNumberChannels)
        for ci in 0..<chans {
            let ch = s.nonInterleaved ? bi : ci
            guard ch < s.mem.count else { continue }
            for band in 0..<3 {
                let k = c.bands[band]
                var m = s.mem[ch][band]
                var i = ci
                for _ in 0..<n {
                    let x = data[i]
                    let y = k[0] * x + k[1] * m[0] + k[2] * m[1] - k[3] * m[2] - k[4] * m[3]
                    m[1] = m[0]; m[0] = x; m[3] = m[2]; m[2] = y
                    data[i] = y
                    i += chans
                }
                s.mem[ch][band] = m
            }
            var i = ci
            for _ in 0..<n { data[i] *= c.preamp; i += chans }
        }
    }
}
