import Foundation

/// Decides from the microphone's level alone when the speaker has finished. Fed about twenty times a second with the average
/// power in dBFS.
///
/// Tuned on recordings made in a car: it follows the background noise (−55 dB parked, −28 dB on the motorway), believes in
/// speech only after a quarter of a second of it, lives with pauses of up to 0.7 s, and ends about 0.9 s after the last word.
struct EndOfSpeech {
    enum State: Equatable {
        /// Nobody has spoken yet.
        case waiting
        case speaking
        case finished
        /// Nobody spoke at all.
        case silence
    }

    struct Rule: Equatable {
        /// Silence that ends a request.
        var pause = 0.85
        /// The same after less than 0.7 s of speech: someone who said "play …" is still thinking.
        var afterLittle = 1.1
        /// Nobody spoke.
        var giveUp = 6.0
        /// No request takes longer.
        var limit = 12.0

        static let short = Rule(pause: 0.65, afterLittle: 0.95)
        static let normal = Rule()
        static let long = Rule(pause: 1.4, afterLittle: 1.7, giveUp: 8)
    }

    private(set) var rule: Rule
    private let usual: Rule
    private(set) var state = State.waiting
    /// When speech began, and the last moment there was any.
    private(set) var began: Double?
    private(set) var lastVoice = 0.0
    /// Short pauses so far, each counted once: 0.35 s of silence after at least 0.3 s of speech. Usually the sentence is over.
    private(set) var pauses = 0
    static let shortPause = 0.35
    /// 0...1 for the animation: how far the voice is above the background.
    private(set) var strength = 0.0

    private var times: [Double] = []
    private var levels: [Double] = []
    private var smooth: [Double] = []
    private var lastTime = 0.0
    private var inPause = false
    private var loud = -60.0
    private var onset = 0.0
    private var above = 0.0
    private var voiced = 0.0

    init(_ rule: Rule = .normal) {
        self.rule = rule
        usual = rule
    }

    /// The DJ has heard what was said so far and knows how much silence is enough. Holds until you speak again.
    mutating func end(after pause: Double) {
        rule.pause = pause
        rule.afterLittle = pause
    }

    mutating func backToUsual() { rule = usual }

    /// You say when it's over (the button is held, or the automatic end is off): only the time limit is left.
    mutating func leaveTheEndToYou() {
        rule.pause = .infinity
        rule.afterLittle = .infinity
        rule.giveUp = .infinity
    }

    /// `t`: seconds since recording began.
    @discardableResult
    mutating func feed(_ power: Float, at t: Double) -> State {
        guard state == .waiting || state == .speaking else { return state }
        let dt = min(0.15, max(0, t - lastTime))
        lastTime = t
        let level = power.isFinite ? Double(min(0, max(-90, power))) : -90
        times.append(t)
        levels.append(level)
        // the average over the last three readings (150 ms)
        let recent = levels.suffix(3).map { pow(10, $0 / 10) }
        let average = 10 * log10(recent.reduce(0, +) / Double(recent.count))
        smooth.append(average)

        let floor = background(at: t)
        strength = min(1, max(0, (level - floor - 3) / 27))
        // the first moments still carry the music, which reaches the car's speakers late over Bluetooth
        guard t > 0.4 else { return state }
        guard t < rule.limit else {
            state = began == nil ? .silence : .finished
            return state
        }

        guard let start = began else {
            onset = level > max(floor + 9, -45) ? onset + dt : max(0, onset - dt)
            if onset > 0.14 {
                began = t - 0.15
                lastVoice = t
                loud = average
                voiced = onset
                above = onset
                state = .speaking
            } else if t >= rule.giveUp {
                state = .silence
            }
            return state
        }

        loud = max(loud - 2.4 * dt, average)
        let threshold = max(floor + max(5, 0.33 * (loud - floor)), -49)
        above = level > threshold ? above + dt : 0
        if above > 0.09 {
            lastVoice = t
            voiced += dt
            inPause = false
        } else if !inPause && voiced >= 0.3 && t - lastVoice >= Self.shortPause {
            inPause = true
            pauses += 1
        }
        // a click, or the end of the music: not speech after all
        if voiced < 0.25 && t - lastVoice >= 0.4 {
            began = nil
            onset = 0
            above = 0
            voiced = 0
            state = .waiting
            return state
        }
        let pause = lastVoice - start >= 0.7 ? rule.pause : rule.afterLittle
        if t - lastVoice >= pause || isSteady(for: pause + 0.3, at: t, since: start) { state = .finished }
        return state
    }

    /// The quietest the last 3.5 seconds have been.
    private func background(at t: Double) -> Double {
        var low = Double.infinity
        for i in stride(from: smooth.count - 1, through: 0, by: -1) {
            if times[i] < t - 3.5 { break }
            // a microphone that is just starting reports digital silence
            if times[i] >= 0.1 && smooth[i] > -75 { low = min(low, smooth[i]) }
        }
        return low.isFinite ? low : -75
    }

    /// Even noise, clearly quieter than the speech before it: the background is louder than it was at the start.
    private func isSteady(for seconds: Double, at t: Double, since start: Double) -> Bool {
        guard t - start >= 0.6 + seconds, let i = times.firstIndex(where: { $0 > t - seconds }) else { return false }
        let tail = levels[i...].sorted(), before = zip(times, levels).filter { $0.0 >= start && $0.0 <= t - seconds }.map(\.1).sorted()
        guard tail.count >= 8, before.count >= 4 else { return false }
        func part(_ a: [Double], _ p: Double) -> Double { a[Int((Double(a.count - 1) * p).rounded())] }
        return part(tail, 0.9) - part(tail, 0.1) < 6 && part(tail, 0.9) < part(before, 0.8) - 7
    }
}
