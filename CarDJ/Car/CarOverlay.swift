import CarPlay

/// CarPlay's screen, as far as the overlay needs it. The tests use a scripted one.
@MainActor
protocol CarStage: AnyObject {
    /// `done(false)`: CarPlay refused.
    func present(_ t: CPTemplate, animated: Bool, done: @escaping @MainActor (Bool) -> Void)
    func dismiss(done: @escaping @MainActor () -> Void)
    var isCovered: Bool { get }
    /// "Now Playing" makes room. `done(true)`: it was there.
    func leaveNowPlaying(done: @escaping @MainActor (Bool) -> Void)
    /// "Now Playing" on top of the lists; back to it when something lies on it already ("Up next").
    func goToNowPlaying(done: @escaping @MainActor () -> Void)
}

/// CarPlay ends an app that stacks more screens than this.
let mostTemplates = 5

extension CPInterfaceController: CarStage {
    @MainActor private var isOnNowPlaying: Bool { topTemplate === CPNowPlayingTemplate.shared || templates.last === CPNowPlayingTemplate.shared }

    func present(_ t: CPTemplate, animated: Bool, done: @escaping @MainActor (Bool) -> Void) {
        guard !isOnNowPlaying else { return done(false) }           // better not to be seen than to end the app
        presentTemplate(t, animated: animated) { ok, _ in Task { @MainActor in done(ok) } }
    }

    func dismiss(done: @escaping @MainActor () -> Void) {
        dismissTemplate(animated: true) { _, _ in Task { @MainActor in done() } }
    }

    var isCovered: Bool { presentedTemplate != nil }

    /// iOS 16 ends an app that puts anything but a list on top of "Now Playing", even the listening screen or a message.
    func leaveNowPlaying(done: @escaping @MainActor (Bool) -> Void) {
        guard isOnNowPlaying else { return done(false) }
        leave(tries: 5) { done(!self.isOnNowPlaying) }
    }

    @MainActor private func leave(tries: Int, done: @escaping @MainActor () -> Void) {
        guard isOnNowPlaying, tries > 0 else { return done() }
        popTemplate(animated: false) { ok, _ in self.soon(after: ok) { self.leave(tries: tries - 1, done: done) } }
    }

    func goToNowPlaying(done: @escaping @MainActor () -> Void) { enter(tries: 5, done: done) }

    @MainActor private func enter(tries: Int, done: @escaping @MainActor () -> Void) {
        let now = CPNowPlayingTemplate.shared, there = templates
        guard !isOnNowPlaying, tries > 0 else { return done() }
        let next: (Bool, Error?) -> Void = { ok, _ in
            self.soon(after: ok) { ok ? done() : self.enter(tries: tries - 1, done: done) }
        }
        if there.contains(where: { $0 === now }) {
            pop(to: now, animated: true, completion: next)
        } else if there.count < mostTemplates {
            pushTemplate(now, animated: true, completion: next)
        } else {
            done()
        }
    }

    /// CarPlay refuses a change while the last one is still moving: a little later, then.
    private func soon(after ok: Bool, _ next: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            if !ok { try? await Task.sleep(nanoseconds: 400_000_000) }
            next()
        }
    }
}

/// What lies over the lists: the greeting, the listening screen, or a message. CarPlay shows one at a time and needs a moment for
/// every change, so they are made one after the other, and only the last wish counts. "Now Playing" can't be covered, so it goes away
/// for that long.
@MainActor
final class CarOverlay {
    var onShown: ((CPTemplate) -> Void)?
    /// Closed with its own button, not from here.
    var onClosed: ((CPTemplate) -> Void)?

    private let stage: CarStage
    private let patience: Double
    private var wanted: CPTemplate?
    private(set) var shown: CPTemplate?
    /// "Now Playing" is to be on top once nothing lies over the lists.
    private var wantsNowPlaying = false
    /// The change under way, by number; 0: none.
    private var changing = 0
    private var changes = 0
    private var timer: Task<Void, Never>?

    /// `patience`: seconds after which a change counts as made even if the car hasn't said so.
    init(_ stage: CarStage, patience: Double = 6) {
        self.stage = stage
        self.patience = patience
    }

    /// `seconds`: after that it goes by itself. nil instead of a template: nothing over the lists.
    func show(_ t: CPTemplate?, seconds: Double? = nil, animated: Bool = true) {
        guard t !== wanted else { return }
        wanted = t
        timer?.cancel()
        if let t, let seconds {
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                if !Task.isCancelled, self?.wanted === t { self?.show(nil) }
            }
        }
        step(animated: animated)
    }

    func showNowPlaying() {
        wantsNowPlaying = true
        step()
    }

    private func step(animated: Bool = true) {
        guard changing == 0 else { return }
        if wanted !== shown {
            if shown == nil, let new = wanted { cover(with: new, animated: animated) } else { uncover() }
        } else if shown == nil, wantsNowPlaying {
            wantsNowPlaying = false
            let number = begin(nil)
            stage.goToNowPlaying { [weak self] in self?.changed(number, to: nil) }
        }
    }

    private func cover(with new: CPTemplate, animated: Bool) {
        let number = begin(new)
        stage.leaveNowPlaying { [weak self] left in
            guard let self else { return }
            if left { self.wantsNowPlaying = true }
            guard self.changing == number, self.wanted === new else { return self.changed(number, to: nil) }
            self.stage.present(new, animated: animated) { [weak self] ok in
                guard let self else { return }
                if !ok, self.wanted === new { self.wanted = nil }
                self.changed(number, to: ok ? new : nil)
                if ok { self.disappeared(new) }         // somebody may have pressed its button before the car was ready
            }
        }
    }

    private func uncover() {
        let number = begin(nil)
        stage.dismiss { [weak self] in self?.changed(number, to: nil) }
    }

    /// A change that ends with `t` over the lists.
    private func begin(_ t: CPTemplate?) -> Int {
        changes += 1
        let number = changes
        changing = number
        Task { [weak self, patience] in
            try? await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            self?.changed(number, to: t)
        }
        return number
    }

    private func changed(_ number: Int, to t: CPTemplate?) {
        guard changing == number else { return }
        changing = 0
        shown = t
        if let t { onShown?(t) }
        step()
    }

    /// CarPlay reports that a template is no longer to be seen. If nobody asked for that here, it was its own button.
    func disappeared(_ t: CPTemplate) {
        guard t === shown, changing == 0, !stage.isCovered else { return }
        shown = nil
        if wanted === t { wanted = nil }
        timer?.cancel()
        onClosed?(t)
        step()
    }
}

/// The screen for talking: a line of text and a picture that moves. CarPlay ignores a change that follows the last one within half
/// a second, so it waits that long.
@MainActor
final class CarVoice {
    enum State: String, CaseIterable {
        case listening, speaking, working

        var words: String {
            switch self {
            case .listening: return "What would you like to hear?"
            case .speaking: return "I'm listening"
            case .working: return "One moment…"
            }
        }

        @MainActor var picture: UIImage { self == .working ? CarPictures.working : CarPictures.listening }
    }

    let template: CPVoiceControlTemplate
    private(set) var state: State
    /// What the car shows, and since when; nil until the screen is up.
    private var inCar: State?
    private var changedAt = Date()
    private var change: Task<Void, Never>?

    /// It begins with `state`.
    init(_ state: State) {
        self.state = state
        let all = [state] + State.allCases.filter { $0 != state }
        template = CPVoiceControlTemplate(voiceControlStates: all.map {
            CPVoiceControlState(identifier: $0.rawValue, titleVariants: [$0.words], image: $0.picture, repeats: true)
        })
    }

    /// The car shows it now, in its first state. What was asked for before that would have been lost.
    func appeared() {
        guard inCar == nil else { return }
        inCar = State(rawValue: template.voiceControlStates.first?.identifier ?? "")
        changedAt = Date()
        catchUp()
    }

    func show(_ new: State) {
        state = new
        if inCar != nil { catchUp() }
    }

    private func catchUp() {
        change?.cancel()
        guard state != inCar else { return }
        change = Task { [weak self] in
            let wait = 0.6 - Date().timeIntervalSince(self?.changedAt ?? .distantPast)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard !Task.isCancelled, let self else { return }
            self.changedAt = Date()
            self.inCar = self.state
            self.template.activateVoiceControlState(withIdentifier: self.state.rawValue)
        }
    }
}
