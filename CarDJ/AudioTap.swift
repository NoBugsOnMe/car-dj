import Accelerate
import AVFoundation
import MediaToolbox
import os

/// Reads the audio as it plays (an MTAudioProcessingTap on each AVPlayerItem, streamed or downloaded)
/// and turns it into 32 log-spaced spectrum bars, 40 Hz – 16 kHz, for the visualizer. It never changes the sound.
final class AudioTap {
    static let shared = AudioTap()
    static let bands = 32

    private let out = OSAllocatedUnfairLock(initialState: [Float](repeating: 0, count: AudioTap.bands))

    /// The latest bar levels, 0...1.
    func levels() -> [Float] { out.withLock { $0 } }

    fileprivate func publish(_ l: [Float]) { out.withLock { $0 = l } }

    func reset() { publish([Float](repeating: 0, count: Self.bands)) }

    /// An audio mix carrying a fresh tap for one item's audio track.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        let state = TapState()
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

/// Per-item analysis state; all buffers allocated up front (the audio thread must not allocate).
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

    init() {
        vDSP_hann_window(&window, vDSP_Length(TapState.n), Int32(vDSP_HANN_NORM))
        setRate(44100)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    func setRate(_ sr: Double) {
        let lo = 40.0, hi = min(16000.0, sr / 2 - 1)
        for b in 0...AudioTap.bands {
            let f = lo * pow(hi / lo, Double(b) / Double(AudioTap.bands))
            edges[b] = max(1, min(TapState.n / 2 - 1, Int(f * Double(TapState.n) / sr)))
        }
        for b in 1...AudioTap.bands where edges[b] <= edges[b - 1] {
            edges[b] = min(TapState.n / 2, edges[b - 1] + 1)
        }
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
