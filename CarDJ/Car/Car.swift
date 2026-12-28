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
    }

    func sceneDidBecomeActive(_ scene: UIScene) { diary("car scene active"); AppModel.shared.openedInCar() }
    func sceneWillResignActive(_ scene: UIScene) { diary("car scene resigns") }
    func sceneDidEnterBackground(_ scene: UIScene) { diary("car scene background"); AppModel.shared.closedInCar() }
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
    /// What was browsed on this drive, to be there at once the next time.
    private var browsed: [Item.Kind: [CarSection]] = [:]
    private var saved = 0
    private var buttons: String?

    private var voice: CarVoice?
    /// Instead of the voice screen when the listener says when the request ends: it has a button for that.
    private var sendAlert: CPAlertTemplate?
    /// Somebody is talking; and what was on when they began.
    private var talking = false
    private var before: UUID?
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
    }

    func close() {
        watches.removeAll()
        CPNowPlayingTemplate.shared.remove(self)
        ([forYou, library] + opened).forEach { $0.stopLoading() }
        model.closedInCar()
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
        overlay.show(CPVoiceControlTemplate(voiceControlStates: [hello]), seconds: 3.5, animated: false)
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
        upNext?.show(CarLists.upNext(p.queue), note: p.long ? "Nothing after this" : "The DJ adds more as you listen")
        showButtons()
        if m.connection.isOffline { countSaved() }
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
        case .jump(let id):
            guard let i = model.player.queue.entries.firstIndex(where: { $0.id == id }) else { return }
            model.player.play(at: i)
            showNowPlaying()
        case .playSaved: await playSaved()
        case .checkConnection: await model.connection.check()
        }
    }

    /// Asks for something and waits until there is music or an answer. The line that was touched shows that it is working.
    private func follow(_ request: () -> Void) async {
        let before = model.player.queue.current?.id
        request()
        while model.talk.phase == .working, model.player.queue.current?.id == before { try? await Task.sleep(nanoseconds: 50_000_000) }
        if model.player.queue.current?.id != before { showNowPlaying() }
    }

    private func playSaved() async {
        let before = model.player.queue.current?.id
        await model.playSavedSongs()
        if model.player.queue.current?.id != before { showNowPlaying() }
    }

    private func browse(_ kind: Item.Kind) async {
        do {
            if browsed[kind] == nil { browsed[kind] = try await everything(kind) }
            let list = makeList(kind.plural)
            list.show(browsed[kind] ?? [], note: "Nothing here yet")
            open(list)
        } catch {
            show(problem: AppError.from(error).errorDescription ?? "", buttons: [])
        }
    }

    /// As much of it as fits into one list in the car, a few hundred at a time.
    private func everything(_ kind: Item.Kind) async throws -> [CarSection] {
        let client = model.library.client, limit = CPListTemplate.maximumItemCount
        async let new = newest(kind)
        var items: [Item] = [], total = 1
        while items.count < min(total, limit) {
            let page = try await client.browse(kind, offset: items.count, limit: min(200, limit - items.count))
            if page.items.isEmpty { break }
            items += page.items
            total = page.total
        }
        return CarLists.all(items, new: await new)
    }

    private func newest(_ kind: Item.Kind) async -> [Item] {
        guard kind == .album || kind == .mix else { return [] }
        return (try? await model.library.client.browse(kind, sort: "recent", limit: 6))?.items ?? []
    }

    private func open(_ list: CarList) {
        let there = screen.templates
        opened.removeAll { l in !there.contains { $0 === l.template } }
        opened.append(list)
        list.template.trailingNavigationBarButtons = [CPBarButton(image: UIImage(systemName: "mic.fill") ?? UIImage()) { [weak self] _ in self?.model.talk.begin() }]
        screen.pushTemplate(list.template, animated: true) { _, _ in }
    }

    // MARK: "Now Playing"

    private func showNowPlaying() {
        overlay.whenGone { [weak self] in
            guard let screen = self?.screen else { return }
            let now = CPNowPlayingTemplate.shared, there = screen.templates
            if there.last === now { return }
            if there.contains(where: { $0 === now }) {
                screen.pop(to: now, animated: true) { _, _ in }
            } else {
                screen.pushTemplate(now, animated: true) { _, _ in }
            }
        }
    }

    /// The microphone and the heart below the song.
    private func showButtons() {
        let liked = model.player.current?.liked == true, new = "\(liked) \(model.player.queue.next != nil)"
        guard new != buttons else { return }
        buttons = new
        func button(_ symbol: String, _ action: @escaping (AppModel) -> Void) -> CPNowPlayingImageButton {
            CPNowPlayingImageButton(image: UIImage(systemName: symbol) ?? UIImage()) { [weak self] _ in
                if let self { action(self.model) }
            }
        }
        let heart = button(liked ? "heart.fill" : "heart") { $0.toggleLike() }
        heart.isSelected = liked
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([button("mic.fill") { $0.talk.begin() }, heart])
        CPNowPlayingTemplate.shared.isUpNextButtonEnabled = model.player.queue.next != nil
    }

    // MARK: talking

    /// The same conversation as on the phone, wherever it was begun: here, on the steering wheel, or on the phone itself.
    private func followTalk() {
        let t = model.talk
        guard t.showing else {
            guard talking else { return }
            talking = false
            voice = nil
            sendAlert = nil
            overlay.show(nil)
            if model.player.queue.current?.id != before { showNowPlaying() }
            return
        }
        if !talking {
            talking = true
            before = model.player.queue.current?.id
        }
        if t.isListening && !model.settings.autoStop {
            let alert = sendAlert ?? CPAlertTemplate(titleVariants: ["Tap Send when you're done", "I'm listening"], actions: [
                CPAlertAction(title: "Send", style: .default) { [weak self] _ in
                    self?.sendAlert = nil           // it closes now, but not because of Cancel
                    self?.model.talk.finish()
                },
                CPAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.model.talk.cancel() },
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

    /// Cancel was pressed.
    private func closed(_ t: CPTemplate) {
        if t === voice?.template || t === sendAlert { model.talk.cancel() }
    }

    // MARK: messages

    /// The DJ's answers are spoken and heard. Only what went wrong comes up on the screen, and goes away by itself.
    private func tell(_ card: Card?) {
        guard let card, card.problem != nil || card.fromTalk else { return }
        var buttons: [(String, @MainActor (Car) -> Void)] = []
        if card.problem?.isConnection == true {
            buttons.append(("Play saved songs", { car in Task { await car.playSaved() } }))
        } else if card.retry {
            buttons.append(("Try again", { $0.model.sendAgain() }))
        } else if card.fromTalk {
            buttons.append(("Talk again", { $0.model.talk.begin() }))
        }
        show(problem: card.text, buttons: buttons)
    }

    private func show(problem text: String, buttons: [(String, @MainActor (Car) -> Void)]) {
        let actions = buttons.map { title, action in
            CPAlertAction(title: title, style: .default) { [weak self] _ in
                self?.overlay.show(nil)
                if let self { action(self) }
            }
        }
        let close = CPAlertAction(title: "Close", style: .cancel) { [weak self] _ in self?.overlay.show(nil) }
        overlay.show(CPAlertTemplate(titleVariants: [text], actions: actions + [close]), seconds: 8)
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
            upNext = list
            refresh()
            open(list)
        }
    }
}
