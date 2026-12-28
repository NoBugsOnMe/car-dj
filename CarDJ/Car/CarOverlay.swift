import CarPlay

/// The part of CarPlay's screen that lies over the lists. The tests use a scripted one.
@MainActor
protocol CarStage: AnyObject {
    /// `done(false)`: CarPlay refused.
    func present(_ t: CPTemplate, animated: Bool, done: @escaping @MainActor (Bool) -> Void)
    func dismiss(done: @escaping @MainActor () -> Void)
    var isCovered: Bool { get }
    /// "Now Playing" makes room. `done(true)`: it was there, and wants to come back.
    func leaveNowPlaying(done: @escaping @MainActor (Bool) -> Void)
    func returnToNowPlaying()
}

/// CarPlay ends an app that stacks more screens than this.
let mostTemplates = 5

extension CPInterfaceController: CarStage {
    @MainActor private var isOnNowPlaying: Bool { topTemplate === CPNowPlayingTemplate.shared || templates.last === CPNowPlayingTemplate.shared }

    /// iOS 16 ends an app that puts anything but a list on top of "Now Playing", even the listening screen or a message.
    func leaveNowPlaying(done: @escaping @MainActor (Bool) -> Void) { leave(tries: 4, left: false, done: done) }

    @MainActor private func leave(tries: Int, left: Bool, done: @escaping @MainActor (Bool) -> Void) {
        guard isOnNowPlaying, tries > 0 else { return done(left) }
        popTemplate(animated: false) { ok, e in
            diary("left Now Playing: \(ok) \(e?.localizedDescription ?? "")")
            Task { @MainActor in
                if !ok { try? await Task.sleep(nanoseconds: 300_000_000) }      // it may still be on its way in
                self.leave(tries: tries - 1, left: left || ok, done: done)
            }
        }
    }

    func returnToNowPlaying() {
        guard !isOnNowPlaying, templates.count < mostTemplates else { return }
        pushTemplate(CPNowPlayingTemplate.shared, animated: true) { ok, _ in diary("back to Now Playing: \(ok)") }
    }

    func present(_ t: CPTemplate, animated: Bool, done: @escaping @MainActor (Bool) -> Void) {
        guard !isOnNowPlaying else { return done(false) }           // better not to be seen than to end the app
        presentTemplate(t, animated: animated) { ok, e in
            diary("presented \(type(of: t)): \(ok) \(e?.localizedDescription ?? "")")
            Task { @MainActor in done(ok) }
        }
    }

    func dismiss(done: @escaping @MainActor () -> Void) {
        dismissTemplate(animated: true) { ok, e in
            diary("dismissed: \(ok) \(e?.localizedDescription ?? "")")
            Task { @MainActor in done() }
        }
    }

    var isCovered: Bool { presentedTemplate != nil }
}

/// What lies over the lists: the greeting, the listening screen, or a message. CarPlay shows one at a time and needs a moment for
/// every change, so they are made one after the other, and only the last wish counts.
@MainActor
final class CarOverlay {
    var onShown: ((CPTemplate) -> Void)?
    /// Closed with its own button, not from here.
    var onClosed: ((CPTemplate) -> Void)?

    private let stage: CarStage
    private let patience: Double
    private var wanted: CPTemplate?
    private(set) var shown: CPTemplate?
    /// The change under way, by number; 0: none.
    private var changing = 0
    private var changes = 0
    private var then: (() -> Void)?
    /// "Now Playing" has made room.
    private var owesNowPlaying = false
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

    /// As soon as nothing lies over the lists: CarPlay can't change them before.
    func whenGone(_ action: @escaping () -> Void) {
        then = action
        step()
    }

    private func step(animated: Bool = true) {
        guard changing == 0 else { return }
        guard wanted !== shown else {
            if shown == nil { free() }
            return
        }
        changes += 1
        let number = changes, new = shown == nil ? wanted : nil
        changing = number
        if let new {
            stage.leaveNowPlaying { [weak self] left in
                guard let self else { return }
                if left { self.owesNowPlaying = true }
                guard self.changing == number, self.wanted === new else { return self.changed(number, to: nil) }
                self.stage.present(new, animated: animated) { [weak self] ok in
                    if !ok, self?.wanted === new { self?.wanted = nil }
                    self?.changed(number, to: ok ? new : nil)
                }
            }
        } else {
            stage.dismiss { [weak self] in self?.changed(number, to: nil) }
        }
        Task { [weak self, patience] in
            try? await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            self?.changed(number, to: new)
        }
    }

    /// Nothing lies over the lists, and nothing is about to.
    private func free() {
        if owesNowPlaying {
            owesNowPlaying = false
            stage.returnToNowPlaying()
        }
        if let action = then {
            then = nil
            action()
        }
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
