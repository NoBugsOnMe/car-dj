import Foundation

/// Most sentences are over at their first short pause. So what was said until then is sent right away, while the microphone
/// stays open; when nothing more is said, the answer is there before the end-of-speech rule would even have sent it.
/// This keeps track of such a call and says what to do next. Pure bookkeeping: `Talk` acts on it.
struct HeadStart: Equatable {
    enum Call: Equatable {
        case none
        /// Sent at a pause, nothing back yet.
        case out
        /// The DJ took it for a complete request and has answered.
        case answer
        /// The DJ thinks there may be more to come.
        case wait
        case failed
    }

    enum Step: Equatable {
        case listen
        case useAnswer
        /// You have finished, and the answer is due any moment.
        case waitForAnswer
        /// Send everything, the normal way.
        case sendAll
    }

    /// Silence after which an early answer counts: long enough not to cut anyone off.
    var sure = 0.6
    /// How long to wait for a call that is out before sending everything again.
    static let patience = 3.0
    static let limit = 4
    /// The DJ expects more: leave more time for it, unless it says how much.
    static let longPause = 1.3

    private(set) var call = Call.none
    private(set) var cuts = 0
    private(set) var cutAt = 0.0

    var mayCut: Bool { cuts < Self.limit && call == .none }

    /// `t`: seconds since recording began, as everywhere here.
    mutating func sent(at t: Double) {
        cuts += 1
        cutAt = t
        call = .out
    }

    /// More was said: the call answers half a sentence.
    mutating func spokeAgain() { call = .none }

    /// What came back; ignored when it is about an older pause.
    mutating func returned(_ c: Call) {
        if call == .out { call = c }
    }

    /// `silence`: since the last word. `ended`: the end-of-speech rule is sure.
    func next(silence: Double, ended: Bool, now: Double) -> Step {
        if call == .answer && (ended || silence >= sure) { return .useAnswer }
        guard ended else { return .listen }
        return call == .out && now - cutAt < Self.patience ? .waitForAnswer : .sendAll
    }
}
