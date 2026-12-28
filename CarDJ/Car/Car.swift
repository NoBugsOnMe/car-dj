import CarPlay
import Combine

/// iOS makes one of these when Car DJ is opened on a CarPlay screen (named in Info.plist, under UISceneConfigurations).
final class CarSceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var car: Car?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        diary("car connects")
        car = Car(interfaceController, model: .shared)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        diary("car leaves")
        car?.close()
        car = nil
        AppModel.shared.closedInCar(self, gone: true)
    }

    func sceneDidBecomeActive(_ scene: UIScene) { diary("car scene active"); AppModel.shared.openedInCar(self) }
    func sceneWillResignActive(_ scene: UIScene) { diary("car scene resigns") }
    func sceneDidEnterBackground(_ scene: UIScene) { diary("car scene background"); AppModel.shared.closedInCar(self) }
}

/// Car DJ on the car's own screen, made of Apple's templates: two lists, "Now Playing", and a screen for talking. There is one of
/// these for as long as the car is connected.
///
/// iOS 16 ends an audio app that uses anything but lists, grids, tab bars, "Now Playing", alerts and the voice screen. Action
/// sheets are only allowed from iOS 17 on.
@MainActor
final class Car: NSObject {
    private let screen: CPInterfaceController
    private let model: AppModel
    private let overlay: CarOverlay
    private lazy var forYou = makeList("For you")
    private lazy var library = makeList("Library")
    /// Lists opened from there.
    private var opened: [CarList] = []
    private var upNext: CarList?
    /// The library's lists as fetched on this drive, and when.
    private var fetched: [Item.Kind: (sections: [CarSection], at: Date)] = [:]
    private var fetching: Task<Void, Never>?
    private var saved = 0
    private var buttons: String?

    private var voice: CarVoice?
    /// Instead of the voice screen when the listener says when the request ends: it has a button for that.
    private var sendAlert: CPAlertTemplate?
    /// Somebody is talking; and what was on, and what the DJ had said last, when they began.
    private var talking = false
    private var before: (music: UUID?, card: UUID?) = (nil, nil)
    /// Asks whether home is still there while the DJ is working.
    private var doubt: Task<Void, Never>?
    private var watches: Set<AnyCancellable> = []

    init(_ screen: CPInterfaceController, model: AppModel) {
        self.screen = screen
        self.model = model
        overlay = CarOverlay(screen)
        super.init()
        CarPictures.scale = max(2, screen.carTraitCollection.displayScale)
        screen.delegate = self
        overlay.onShown = { [weak self] t in
            if let voice = self?.voice, voice.template === t { voice.appeared() }
        }
        overlay.onClosed = { [weak self] t in self?.closed(t) }

        for (list, symbol) in [(forYou, "star.fill"), (library, "square.grid.2x2.fill")] {
            list.template.tabTitle = list.template.title
            list.template.tabImage = UIImage(systemName: symbol)
        }
        refresh()
        screen.setRootTemplate(CPTabBarTemplate(templates: [forYou.template, library.template]), animated: false) { [weak self] _, _ in
            Task { @MainActor in self?.greet() }
        }
        let now = CPNowPlayingTemplate.shared
        now.add(self)
        now.upNextTitle = "Up next"
        watch()
        fetchAhead()
    }

    func close() {
        watches.removeAll()
        fetching?.cancel()
        doubt?.cancel()
        CPNowPlayingTemplate.shared.remove(self)
        ([forYou, library] + opened).forEach { $0.stopLoading() }
    }

    private func watch() {
        let m = model
        Publishers.MergeMany([m.library.objectWillChange, m.settings.objectWillChange, m.connection.objectWillChange, m.player.objectWillChange])
            .debounce(for: .seconds(0.2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &watches)
        m.talk.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.followTalk() }.store(in: &watches)
        m.$card.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] in self?.tell($0) }.store(in: &watches)
    }

    /// A few words when the app opens in the car, if the listener wants that (Settings, In the car).
    private func greet() {
        let words = model.settings.carGreeting.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !talking else { return }
        let hello = CPVoiceControlState(identifier: "greeting", titleVariants: [words], image: CarPictures.heart, repeats: true)
        overlay.show(CPVoiceControlTemplate(voiceControlStates: [hello]), seconds: AppEnvironment.isTest ? 20 : 3.5, animated: false)
    }

    // MARK: the lists

    private func makeList(_ title: String) -> CarList {
        CarList(title, settings: model.settings) { [weak self] action, done in
            guard let self else { return done() }
            Task {
                await self.act(action)
                done()
            }
        }
    }

    private func refresh() {
        let m = model, p = m.player
        if m.settings.isConfigured {
            forYou.show(CarLists.forYou(.init(home: m.library.home, picks: m.library.picks, presets: m.settings.presets, recent: m.library.recent,
                                              paused: p.isPlaying ? nil : p.current, problem: m.connection.problem, saved: saved)))
            library.show(m.library.supported ? CarLists.library(m.library.home) : [], note: "The DJ on your PC is too old for this")
        } else {
            for list in [forYou, library] { list.show([], note: "Open Car DJ on the iPhone to set it up") }
        }
        if let upNext { showQueue(in: upNext) }
        showButtons()
        if m.connection.isOffline { countSaved() }
    }

    private func showQueue(in list: CarList) {
        list.show(CarLists.upNext(model.player.queue), note: model.player.long ? "Nothing after this" : "The DJ adds more as you listen")
    }

    private func countSaved() {
        Task {
            let n = await model.player.songs.saved().count
            guard n != saved else { return }
            saved = n
            refresh()
        }
    }

    private func act(_ action: CarRow.Action) async {
        switch action {
        case .talk: model.talk.begin()
        case .resume:
            model.player.play()
            showNowPlaying()
        case .ask(let words): await follow { model.ask(words, source: "pick") }
        case .play(let item): await follow { model.play(item) }
        case .browse(let kind): await browse(kind)
        case .open(let title, let items):
            let list = makeList(title)
            list.show([CarSection(rows: items.map(CarLists.line))])
            open(list)
        case .jump(let id):
            guard let i = model.player.queue.entries.firstIndex(where: { $0.id == id }) else { return }
            model.player.play(at: i)
            showNowPlaying()
        case .playSaved: await playSaved()
        case .checkConnection: await model.connection.check()
        }
    }

    /// Changes when something new is put on, not with every song.
    private var music: UUID? { model.player.queue.entries.first?.id }

    /// Asks for something and waits until there is music or an answer. The line that was touched shows that it is working.
    private func follow(_ request: () -> Void) async {
        let old = music
        request()
        while model.talk.phase == .working, music == old { try? await Task.sleep(nanoseconds: 50_000_000) }
        if music != old { showNowPlaying() }
    }

    private func playSaved() async {
        let old = music
        await model.playSavedSongs()
        if music != old { showNowPlaying() }
    }

    private func browse(_ kind: Item.Kind) async {
        if let known = fetched[kind] {
            let list = showAll(kind, known.sections)
            // something may be new since then: it comes in a moment later
            guard Date().timeIntervalSince(known.at) > 60 else { return }
            Task {
                guard let now = try? await fetch(kind) else { return }
                list.show(now, note: Self.nothing)
            }
            return
        }
        do {
            let all = try await fetch(kind)
            if isInLibrary { showAll(kind, all) }
        } catch {
            if isInLibrary { message(AppError.from(error).errorDescription ?? "") }
        }
    }

    private static let nothing = "Nothing here yet"

    @discardableResult
    private func showAll(_ kind: Item.Kind, _ sections: [CarSection]) -> CarList {
        let list = makeList(kind.plural)
        list.show(sections, note: Self.nothing)
        open(list)
        return list
    }

    /// Over a bad connection a list takes a while. By then the driver may have gone on to something else, or be talking.
    private var isInLibrary: Bool { screen.templates.count == 1 && !talking }

    /// All lists, before anybody asks for them: together they are smaller than half a minute of music.
    private func fetchAhead() {
        fetching = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            for kind in CarLists.kinds {
                guard !Task.isCancelled, let self, self.model.settings.isConfigured else { return }
                if self.fetched[kind] == nil { _ = try? await self.fetch(kind) }
            }
        }
    }

    /// Everything of one kind, a few hundred at a time.
    private func fetch(_ kind: Item.Kind) async throws -> [CarSection] {
        let client = model.library.client
        async let new = newest(kind)
        var items: [Item] = [], total = 1
        while items.count < total {
            let page = try await client.browse(kind, offset: items.count, limit: 200)
            if page.items.isEmpty { break }
            items += page.items
            total = page.total
        }
        let all = CarLists.all(items, new: await new, limit: CPListTemplate.maximumItemCount)
        fetched[kind] = (all, Date())
        return all
    }

    private func newest(_ kind: Item.Kind) async -> [Item] {
        guard kind == .album || kind == .mix else { return [] }
        return (try? await model.library.client.browse(kind, sort: "recent", limit: 6))?.items ?? []
    }

    /// On top of what is there now. CarPlay ends an app that stacks more than five; and a second touch may come while the list is
    /// still on its way.
    @discardableResult
    private func open(_ list: CarList) -> Bool {
        let there = screen.templates
        guard there.count < Self.mostTemplates, (there.last as? CPListTemplate)?.title != list.template.title else { return false }
        opened.removeAll { l in !there.contains { $0 === l.template } }
        opened.append(list)
        list.template.trailingNavigationBarButtons = [CPBarButton(image: UIImage(systemName: "mic.fill") ?? UIImage(), handler: does { $0.model.talk.begin() })]
        screen.pushTemplate(list.template, animated: true) { _, _ in }
        return true
    }

    private static let mostTemplates = 5

    // MARK: "Now Playing"

    private func showNowPlaying() {
        overlay.whenGone { [weak self] in
            guard let screen = self?.screen else { return }
            let now = CPNowPlayingTemplate.shared, there = screen.templates
            if there.last === now { return }
            if there.contains(where: { $0 === now }) {
                screen.pop(to: now, animated: true) { _, _ in }
            } else if there.count < Self.mostTemplates {
                screen.pushTemplate(now, animated: true) { _, _ in }
            }
        }
    }

    /// The microphone and the heart below the song.
    private func showButtons() {
        let liked = model.player.current?.liked == true, new = "\(liked) \(model.player.queue.next != nil)"
        guard new != buttons else { return }
        buttons = new
        let mic = CPNowPlayingImageButton(image: UIImage(systemName: "mic.fill") ?? UIImage(), handler: does { $0.model.talk.begin() })
        let heart = CPNowPlayingImageButton(image: UIImage(systemName: liked ? "heart.fill" : "heart") ?? UIImage(), handler: does { $0.model.toggleLike() })
        heart.isSelected = liked
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([mic, heart])
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = model.player.queue.next != nil
    }

    /// For CarPlay's buttons, which may call from any thread.
    private func does(_ action: @escaping @MainActor (Car) -> Void) -> (Any) -> Void {
        { [weak self] _ in
            Task { @MainActor in
                if let self { action(self) }
            }
        }
    }

    // MARK: talking

    /// The same conversation as on the phone, wherever it was begun: here, on the steering wheel, or on the phone itself.
    private func followTalk() {
        let t = model.talk
        askHome(while: t.phase == .working)
        guard t.showing else {
            guard talking else { return }
            talking = false
            voice = nil
            sendAlert = nil
            overlay.show(nil)
            if music != before.music { showNowPlaying() } else { showWords() }
            return
        }
        if !talking {
            talking = true
            before = (music, model.card?.id)
        }
        if t.isListening && !model.settings.autoStop {
            let alert = sendAlert ?? CPAlertTemplate(titleVariants: ["Tap Send when you're done", "I'm listening"], actions: [
                CPAlertAction(title: "Send", style: .default, handler: does { $0.model.talk.finish() }),
            ])
            sendAlert = alert
            overlay.show(alert)
        } else {
            // a pause for breath doesn't change the words again
            let spoke = t.speaking || voice?.state == .speaking
            let now: CarVoice.State = !t.isListening ? .working : spoke ? .speaking : .listening
            let v = voice ?? CarVoice(now)
            voice = v
            v.show(now)
            overlay.show(v.template)
        }
    }

    /// Cancel was pressed on the voice screen.
    private func closed(_ t: CPTemplate) {
        if t === voice?.template { model.talk.cancel() }
    }

    /// When home doesn't answer at all (WireGuard is off, the PC asleep), a request waits for minutes. Nobody should have to on the
    /// road: when home is silent twice in a row, that's it.
    private func askHome(while working: Bool) {
        guard working else {
            doubt?.cancel()
            doubt = nil
            return
        }
        guard doubt == nil else { return }
        doubt = Task { [weak self] in
            var silent = 0
            while silent < 2 {
                if silent == 0 { try? await Task.sleep(nanoseconds: 6_000_000_000) }
                guard !Task.isCancelled, let self else { return }
                silent = await self.model.connection.check() ? 0 : silent + 1
            }
            guard !Task.isCancelled, let self else { return }
            let problem = self.model.connection.problem ?? .homeUnreachable
            self.model.talk.cancel()
            self.tell(Card(text: problem.errorDescription ?? "", problem: problem))
        }
    }

    // MARK: messages

    /// The DJ's answers are spoken and heard. Only what went wrong comes up on the screen.
    private func tell(_ card: Card?) {
        guard let card, card.problem != nil || card.fromTalk else { return }
        if card.fromTalk {
            message(card.text, button: "Talk again", seconds: 5) { $0.model.talk.begin() }
        } else if card.problem?.isConnection == true {
            Task {
                guard await !model.player.songs.saved().isEmpty else { return message(card.text) }
                message(card.text, button: "Play saved songs") { car in Task { await car.playSaved() } }
            }
        } else if card.retry {
            message(card.text, button: "Try again") { car in Task { await car.follow { car.model.sendAgain() } } }
        } else {
            message(card.text)
        }
    }

    /// The DJ's answer to somebody who has switched its voice off.
    private func showWords() {
        guard model.settings.speak == .off, let card = model.card, card.id != before.card, card.problem == nil, !card.fromTalk, !card.text.isEmpty else { return }
        message(card.text, seconds: 6)
    }

    /// An audio app's message has room for one button; CarPlay drops all others. So it goes away by itself, too.
    private func message(_ text: String, button: String = "OK", seconds: Double = 8, _ action: @escaping @MainActor (Car) -> Void = { _ in }) {
        let short = text.components(separatedBy: ". ")[0]           // for small screens
        let button = CPAlertAction(title: button, style: .default, handler: does {
            $0.overlay.show(nil)
            action($0)
        })
        overlay.show(CPAlertTemplate(titleVariants: short == text ? [text] : [text, short], actions: [button]), seconds: seconds)
    }
}

extension Car: CPInterfaceControllerDelegate {
    nonisolated func templateWillAppear(_ aTemplate: CPTemplate, animated: Bool) {
        Task { @MainActor in
            diary("will appear \(type(of: aTemplate))")
            opened.first { $0.template === aTemplate }?.loadCovers()
        }
    }

    nonisolated func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        Task { @MainActor in
            diary("did disappear \(type(of: aTemplate)), covered \(screen.presentedTemplate != nil)")
            opened.first { $0.template === aTemplate }?.stopLoading()
            overlay.disappeared(aTemplate)
        }
    }
}

extension Car: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in
            let list = makeList("Up next")
            showQueue(in: list)
            if open(list) { upNext = list }
        }
    }
}
