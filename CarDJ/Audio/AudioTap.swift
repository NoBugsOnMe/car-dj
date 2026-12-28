import Accelerate
import AVFoundation
import MediaToolbox
import os

/// Sits in the audio path of every song (an MTAudioProcessingTap on its AVPlayerItem). It makes songs equally loud,
/// and it turns what is heard into 32 log-spaced spectrum bars, 40 Hz – 16 kHz, for the visualizer.
final class AudioTap {
    static let shared = AudioTap()
    static let bands = 32

    private let out = OSAllocatedUnfairLock(initialState: [Float](repeating: 0, count: AudioTap.bands))

    /// The latest bar levels, 0...1.
    func levels() -> [Float] { out.withLock { $0 } }

    fileprivate func publish(_ l: [Float]) { out.withLock { $0 = l } }

    func clear() { out.withLock { l in for i in l.indices { l[i] = 0 } } }

    /// An audio mix carrying a fresh tap for one item's audio track. `gain` in dB.
    func audioMix(for track: AVAssetTrack, gain: Double) -> AVAudioMix? {
        let state = TapState(gain: Loudness.factor(gain))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(state).toOpaque()),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: nil, process: tapProcess)
        var tap: Unmanaged<MTAudioProcessingTap>?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                         kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let t = tap?.takeRetainedValue() else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = t
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

/// Makes songs equally loud without ever distorting: the gain is held back wherever a peak would go over the top.
struct Loudness {
    /// Just under full scale.
    static let ceiling: Float = 0.97

    /// dB -> factor, within what the DJ service may ask for.
    static func factor(_ dB: Double) -> Float { dB.isFinite ? Float(pow(10, min(8, max(-20, dB)) / 20)) : 1 }

    let target: Float
    private(set) var current: Float = 1
    private var room: Float = 1

    init(target: Float) {
        self.target = target
        current = target       // no fade at the start of a song
    }

    /// The factor for the next stretch of audio whose loudest sample is `peak`. Down at once, back up over ~0.3 s.
    mutating func next(peak: Float, seconds: Float) -> Float {
        let over = peak * target
        let allowed = over > Self.ceiling ? Self.ceiling / over : 1
        let recovered = room + (1 - room) * (1 - expf(-seconds / 0.3))
        room = min(allowed, recovered)
        return target * room
    }

    /// Applies it: `samples` holds `frames` frames of `channels` interleaved channels.
    /// Runs on the audio thread: no allocation, no locks.
    static func apply(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int, from: Float, to: Float) {
        // the change itself takes 64 frames (1.5 ms), so it makes no click
        let ramp = from == to ? 0 : min(64, frames)
        for i in 0..<ramp {
            let g = from + (to - from) * Float(i + 1) / Float(ramp)
            for c in 0..<channels { samples[i * channels + c] *= g }
        }
        let rest = (frames - ramp) * channels
        if rest > 0 && to != 1 {
            var g = to
            vDSP_vsmul(samples + ramp * channels, 1, &g, samples + ramp * channels, 1, vDSP_Length(rest))
        }
        var low: Float = -1, high: Float = 1
        vDSP_vclip(samples, 1, &low, &high, samples, 1, vDSP_Length(frames * channels))
    }

    mutating func settle(_ g: Float) { current = g }
}

/// Per-item state; all buffers allocated up front (the audio thread must not allocate).
private final class TapState {
    static let log2n: vDSP_Length = 10
    static let n = 1 << 10                       // 1024-point FFT, ~43 updates a second at 44.1 kHz
    let fft = vDSP_create_fftsetup(TapState.log2n, FFTRadix(kFFTRadix2))!
    var window = [Float](repeating: 0, count: TapState.n)
    var buf = [Float](repeating: 0, count: TapState.n)
    var windowed = [Float](repeating: 0, count: TapState.n)
    var real = [Float](repeating: 0, count: TapState.n / 2)
    var imag = [Float](repeating: 0, count: TapState.n / 2)
    var power = [Float](repeating: 0, count: TapState.n / 2)
    var levels = [Float](repeating: 0, count: AudioTap.bands)
    var edges = [Int](repeating: 1, count: AudioTap.bands + 1)
    var fill = 0
    var nonInterleaved = true
    var isFloat = true
    var rate: Float = 44100
    var loudness: Loudness

    init(gain: Float) {
        loudness = Loudness(target: gain)
        vDSP_hann_window(&window, vDSP_Length(TapState.n), Int32(vDSP_HANN_NORM))
        setRate(44100)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    func setRate(_ sr: Double) {
        rate = Float(sr)
        let lo = 40.0, hi = min(16000.0, sr / 2 - 1)
        for b in 0...AudioTap.bands {
            let f = lo * pow(hi / lo, Double(b) / Double(AudioTap.bands))
            edges[b] = max(1, min(TapState.n / 2 - 1, Int(f * Double(TapState.n) / sr)))
        }
        for b in 1...AudioTap.bands where edges[b] <= edges[b - 1] {
            edges[b] = min(TapState.n / 2, edges[b - 1] + 1)
        }
    }

    func level(_ abl: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard loudness.target != 1, frames > 0 else { return }
        var peak: Float = 0
        for b in abl {
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            var m: Float = 0
            vDSP_maxmgv(p, 1, &m, vDSP_Length(frames * (nonInterleaved ? 1 : Int(b.mNumberChannels))))
            peak = max(peak, m)
        }
        let from = loudness.current
        let to = loudness.next(peak: peak, seconds: Float(frames) / rate)
        for b in abl {
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            Loudness.apply(p, frames: frames, channels: nonInterleaved ? 1 : Int(b.mNumberChannels), from: from, to: to)
        }
        loudness.settle(to)
    }

    func analyse() {
        let n = TapState.n
        vDSP_vmul(buf, 1, window, 1, &windowed, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { p in
                    p.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, TapState.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }
        let scale = 1 / Float(n * n)
        for b in 0..<AudioTap.bands {
            var sum: Float = 0
            for i in edges[b]..<edges[b + 1] { sum += power[i] }
            let mean = sum / Float(max(1, edges[b + 1] - edges[b])) * scale
            // -72 dB -> 0, -12 dB -> 1, with a gentle tilt so the highs aren't always flat
            let db = 10 * log10f(mean + 1e-12) + Float(b) * 0.35
            levels[b] = min(1, max(0, (db + 72) / 60))
        }
        AudioTap.shared.publish(levels)
    }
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
    s.nonInterleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    s.isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
    s.setRate(f.mSampleRate)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let s = Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    guard s.isFloat else { return }
    let abl = UnsafeMutableAudioBufferListPointer(bufferList)
    s.level(abl, frames: Int(framesOut.pointee))
    guard let first = abl.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
    // the first channel (left) is enough for a picture of the music
    let stride = s.nonInterleaved ? 1 : max(1, Int(first.mNumberChannels))
    var i = 0
    for _ in 0..<Int(framesOut.pointee) {
        s.buf[s.fill] = data[i]
        s.fill += 1
        i += stride
        if s.fill == TapState.n {
            s.analyse()
            s.fill = 0
        }
    }
}
