import AVFoundation
import Combine
import UIKit

/// What the DJ is playing, as a whole: shown above the song and saved with the queue.
struct Mix: Codable, Equatable {
    var title = ""
    var kind: String?
    var summary = ""
}

/// The DJ's latest answer, shown over the cover until it is dealt with.
struct Card: Equatable, Identifiable {
    let id = UUID()
    var heard: String?
    var text: String
    var choices: [Item] = []
    var request: Int?
    var undo = false
    var problem: AppError?
    /// The last request can be sent again.
    var retry = false
    /// From the microphone, not from the DJ: "I didn't hear anything."
    var fromTalk = false
}

/// How long the last request took, in milliseconds.
struct ResponseTimes: Equatable {
    var listening: Int?
    var tapToSend: Int?
    var heard: Int?
    var answer: Int?
    var sound: Int?
    /// On the way from the answer to the sound, see `Player.steps`.
    var data: Int?
    var ready: Int?
    var playing: Int?
    /// From the last word, which is what the listener feels.
    var wordToAnswer: Int?
    var wordToSound: Int?
    /// How often the recording was cut at a pause, and whether the answer to such a cut was used.
    var cuts = 0
    var ahead = false
    /// From the tap until the microphone was open.
    var microphone: Int?

    var report: [String: Any] {
        var r: [String: Any] = ["what": "request", "ahead": ahead ? 1 : 0, "cuts": cuts]
        r["listening"] = listening
        r["tap_to_send"] = tapToSend
        r["send_to_heard"] = heard
        r["send_to_answer"] = answer
        r["answer_to_sound"] = sound
        r["answer_to_data"] = data
        r["answer_to_ready"] = ready
        r["answer_to_playing"] = playing
        r["last_word_to_answer"] = wordToAnswer
        r["last_word_to_sound"] = wordToSound
        r["mic_ms"] = microphone
        return r
    }
}

enum Sheet: String, Identifiable {
    case library, queue, actions, settings, setup, whatsNew
    var id: String { rawValue }
}

/// Ties it together: requests to the DJ, what to do with its answers, and what the outside world does to the sound.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings = Settings.shared
    let connection: Connection
    let player: Player
    let talk: Talk
    let library: Library
    private let speaker: Speaker
    private let session: AudioSession

    @Published private(set) var mix = Mix()
    @Published var card: Card?
    @Published var sheet: Sheet?
    /// A short confirmation at the bottom ("Added to the queue").
    @Published private(set) var notice: String?
    @Published private(set) var times: ResponseTimes?

    /// The request being worked on, kept so that it can be sent again.
    private struct Request {
        var text: String?
        var recording: Talk.Recording?
        var source: String
        var ended = Date()
    }

    private var lastRequest: Request?
    private var working: Task<Void, Never>?
    /// What was sent at a pause, and its answer, until it is clear whether that was all.
    private var ahead: Task<Void, Never>?
    private var early: (answer: Answer, times: ResponseTimes)?
    private var firstID: String?
    private var askingMore = false
    /// The answer has come and its music hasn't started yet.
    private var answeredAt: Date?
    private var lastWord: Date?
    private var wasPlaying = false
    private var cardTimer: Task<Void, Never>?
    private var noticeTimer: Task<Void, Never>?
    private var saveTimer: Task<Void, Never>?
    private var watches: Set<AnyCancellable> = []

    private var dj: DJClient { DJClient(settings: settings) }
    private var navidrome: Subsonic { Subsonic(settings: settings) }

    private init() {
        connection = Connection(settings: settings)
        player = Player(settings: settings, connection: connection)
        session = AudioSession(settings: settings)
        talk = Talk(settings: settings, microphone: Self.microphone(session))
        library = Library(settings: settings, connection: connection)
        speaker = Speaker(settings: settings)
        connectParts()
        restore()
        diary("model made, app was \(UIApplication.shared.applicationState.rawValue)")
    }

    private static func microphone(_ session: AudioSession) -> Microphone {
        #if DEBUG
        if AppEnvironment.overrides["CARDJ_FAKE_MIC"] == "1" { return ScriptedMicrophone() }
        #endif
        return PhoneMicrophone(session: session)
    }

    private func connectParts() {
        player.onTrackStarted = { [weak self] t in self?.dj.played(t.id) }
        player.onQueueLow = { [weak self] in self?.askForMore() }
        player.onAnotherMix = { [weak self] in self?.ask("play another mix", source: "pick") }
        player.onProgress = { [weak self] t, position, duration in self?.dj.progress(t.id, position: position, duration: duration) }
        player.onChange = { [weak self] in self?.saveSoon() }
        player.onSound = { [weak self] in self?.soundStarted() }
        player.onLike = { [weak self] t, liked in self?.like(t, liked) }
        player.onDislike = { [weak self] t in self?.dislike(t) }
        player.onTalk = { [weak self] in self?.talk.toggle() }

        talk.onMusic = { [weak self] level in
            guard let self else { return }
            switch level {
            case .silent:
                self.working?.cancel()          // a new request replaces the one being worked on
                self.dropAhead()
                self.speaker.stop()
                self.dj.warm()
                self.player.duck(to: 0, over: 0)
            case .low: self.player.duck(to: 0.35, over: 0.3)
            case .normal: self.player.duck(to: 1, over: 0.3)
            }
        }
        talk.onRecording = { [weak self] r in self?.send(Request(recording: r, source: "mic")) }
        talk.maySendAhead = { [weak self] in self?.connection.takesBack == true }
        talk.onAhead = { [weak self] r in self?.sendAhead(r) }
        talk.onAheadDropped = { [weak self] in self?.dropAhead() }
        talk.onAheadUsed = { [weak self] r in self?.useAhead(r) }
        talk.onForget = { [weak self] ticket in
            self?.dropAhead()
            self?.dj.forget(ticket)
        }
        talk.onProblem = { [weak self] text in self?.show(Card(text: text, fromTalk: true)) }
        talk.onCancel = { [weak self] in self?.working?.cancel() }

        speaker.onTalking = { [weak self] on in
            guard let self, !self.talk.isListening else { return }
            self.player.duck(to: on ? 0.25 : 1, over: 0.3)
        }
        connection.onReconnect = { [weak self] in
            self?.player.connectionIsBack()
            Task { await self?.library.refresh() }
        }
        session.onEvent = { [weak self] e in self?.audioEvent(e) }
        session.onSwitch = { [weak self] in
            guard let self else { return }
            if !self.session.isReady { self.talk.microphone.discard() }
            self.player.keepGoing { [weak self] in self?.session.isWhereItWas == true }
        }
        settings.$keepMicReady.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.talk.isListening else { return }
                self.session.rest()
            }.store(in: &watches)

        player.$status.combineLatest(settings.$keepAwake).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIdleTimer() }.store(in: &watches)
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIdleTimer() }.store(in: &watches)
        settings.$lockScreenHeart.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.player.updateCommands() }.store(in: &watches)
        settings.$cacheLimitGB.dropFirst().sink { [weak self] gb in
            guard let songs = self?.player.songs else { return }
            Task { await songs.setLimit(Int64(gb) << 30) }
        }.store(in: &watches)
    }

    // MARK: the app comes and goes

    /// To be seen on the phone, and on the car's own screen (CarPlay). With the app open in the car, iOS counts it as being in
    /// front even while the phone is locked: it may use the microphone.
    private var isOnPhone = false { didSet { updateIdleTimer() } }
    private var isInCar: Bool { car != nil }
    /// Which screen that is: after a quick reconnect the new one may come before the old one has gone.
    private var car: ObjectIdentifier? { didSet { updateIdleTimer() } }

    func becameActive() {
        isOnPhone = true
        session.activate()
        talk.microphone.prepare()
        guard settings.isConfigured else {
            if sheet == nil { sheet = .setup }
            return
        }
        lookHome()
        if sheet == nil, settings.seenVersion != AppEnvironment.version, !AppEnvironment.isTest || AppEnvironment.overrides["CARDJ_NEWS"] == "1" {
            sheet = .whatsNew
        }
    }

    func wentToBackground() {
        isOnPhone = false
        left()
    }

    /// The audio session is left alone here: what is playing in the car goes on until there is something else to hear.
    func openedInCar(_ screen: AnyObject) {
        car = ObjectIdentifier(screen)
        if settings.isConfigured { lookHome() }
    }

    /// `gone`: the car itself, not only Car DJ's place on its screen.
    func closedInCar(_ screen: AnyObject, gone: Bool = false) {
        if let car, car != ObjectIdentifier(screen) { return }
        car = nil
        // an answer that came now would play over the phone's speaker
        if gone && !isOnPhone && talk.phase != .idle { talk.cancel() }
        left()
    }

    private func left() {
        if !isOnPhone && !isInCar {
            if talk.isListening { talk.cancel() }
            talk.microphone.discard()
        }
        save()
    }

    private func lookHome() {
        dj.warm()
        Task {
            await connection.check()
            await library.refresh()
            await showLastQueue()
        }
    }

    /// cardj://listen, cardj://ask?text=…, cardj://play, cardj://pause
    func open(_ url: URL) {
        guard url.scheme == "cardj" else { return }
        switch url.host {
        case "listen", "talk":
            sheet = nil
            if !talk.isListening { talk.begin() }
        case "ask":
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if let text = q?.first(where: { $0.name == "text" })?.value, !text.isEmpty {
                sheet = nil
                ask(text, source: "siri")
            }
        case "play": player.play()
        case "pause": player.pause()
        default: break
        }
    }

    private func updateIdleTimer() {
        let charging = [.charging, .full].contains(UIDevice.current.batteryState)
        let awake = settings.keepAwake == .always || (settings.keepAwake == .charging && charging)
        // open only on the car's screen: the phone may go dark
        UIApplication.shared.isIdleTimerDisabled = awake && player.isPlaying && (isOnPhone || !isInCar)
    }

    private func audioEvent(_ e: AudioSession.Event) {
        switch e {
        case .interrupted:
            wasPlaying = wasPlaying || player.isMeantToPlay
            if talk.isListening { talk.cancel() }
            speaker.stop()
            player.pausedFromOutside()
        case .interruptionEnded(let resume):
            session.activate()
            if resume && wasPlaying { player.play() }
            wasPlaying = false
        case .outputLost:
            player.pause()
        case .outputFound:
            guard settings.playWhenCarConnects, !player.isPlaying, player.current != nil else { return }
            Task {
                // the car needs a moment before it plays what it is sent
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !self.player.isPlaying { self.player.play() }
            }
        case .reset:
            talk.microphone.discard()
            if player.isPlaying {
                player.pause()
                player.play()
            }
        }
    }

    // MARK: requests

    /// Words instead of a recording: typed, a button, Siri.
    func ask(_ text: String, source: String = "text") {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        talk.beginWorking(on: t)
        send(Request(text: t, source: source))
    }

    /// The same for Siri, which waits for the answer and reads it out.
    func askAndWait(_ text: String) async -> String {
        guard settings.isConfigured else { return AppError.notConfigured.errorDescription ?? "" }
        session.activateForSiri()
        talk.beginWorking(on: text)
        send(Request(text: text, source: "siri"), spoken: false)
        await working?.value
        return card?.text ?? "Done."
    }

    /// The same without the DJ: what is in the queue.
    func playForSiri(_ start: @MainActor (Player) -> Void) {
        session.activateForSiri()
        start(player)
    }

    func sendAgain() {
        guard var r = lastRequest else { return }
        r.ended = Date()
        talk.beginWorking(on: r.text)
        send(r)
    }

    private func send(_ request: Request, spoken: Bool = true) {
        guard settings.isConfigured else {
            talk.answered(ok: false)
            sheet = .setup
            return
        }
        start(request)
        working = Task { await run(request, spoken: spoken) }
    }

    /// Makes room for the answer to this request.
    private func start(_ request: Request) {
        working?.cancel()
        dropAhead()
        lastRequest = request
        lastWord = request.recording?.lastWord
        firstID = nil
        answeredAt = nil
        hideCard()
        speaker.stop()
    }

    private func context(_ source: String) -> DJClient.Context {
        .init(nowPlaying: player.current?.id, position: player.clock.elapsed, source: source)
    }

    private func run(_ request: Request, spoken: Bool) async {
        let sent = Date(), r = request.recording
        var t = ResponseTimes(listening: r.map { Int($0.seconds * 1000) }, tapToSend: Self.ms(request.ended, sent), cuts: r?.cuts ?? 0, microphone: r?.opened)
        var done = false
        // over a bad connection the request is tried again for a few seconds before giving up
        for wait in [0, 1, 2, 4] as [UInt64] {
            if wait > 0 { try? await Task.sleep(nanoseconds: wait * 1_000_000_000) }
            if Task.isCancelled { return }
            do {
                var received = false
                try await dj.command(text: request.text, audio: r?.parts ?? [], ticket: r?.ticket, context: context(request.source)) { [weak self] e in
                    guard let self, !Task.isCancelled else { return }
                    received = true
                    switch e {
                    case .heard(let words):
                        t.heard = Self.ms(sent, Date())
                        self.talk.heard = words
                    case .first(let track, let title):
                        t.answer = Self.ms(sent, Date())
                        self.answerIsHere(t, music: true)
                        self.firstID = track.id
                        if let title { self.mix = Mix(title: title, summary: "") }
                        self.player.start([track])
                        self.talk.musicStarted()
                    case .result(let a):
                        done = true
                        guard !a.stale else { return self.talk.forget() }
                        if t.answer == nil {
                            t.answer = Self.ms(sent, Date())
                            self.answerIsHere(t, music: a.startsMusic)
                        }
                        self.apply(a, asked: request.text, spoken: spoken)
                    case .wait: break       // only for what is sent at a pause
                    }
                }
                if done { return }
                if received { throw AppError.homeUnreachable }      // cut off in the middle
                throw AppError.server("The DJ didn't answer.")
            } catch {
                if Task.isCancelled { return }
                let e = AppError.from(error)
                if e.isConnection && wait < 4 && firstID == nil { continue }
                fail(e, heard: talk.heard)
                return
            }
        }
    }

    // MARK: a head start

    /// What was said until a pause, while the microphone is still open. The answer is kept until it is clear that this was all.
    private func sendAhead(_ r: Talk.Recording) {
        dropAhead()
        let sent = Date()
        ahead = Task { [weak self] in
            guard let self else { return }
            var t = ResponseTimes(listening: Int(r.seconds * 1000), cuts: r.cuts, ahead: true, microphone: r.opened)
            try? await self.dj.command(audio: r.parts, ticket: r.ticket, ahead: true, context: self.context("mic")) { [weak self] e in
                guard let self, !Task.isCancelled else { return }
                switch e {
                case .heard(let words):
                    t.heard = Self.ms(sent, Date())
                    self.talk.aheadHeard(words)
                case .result(let a) where !a.stale:
                    t.answer = Self.ms(sent, Date())
                    self.early = (a, t)
                    self.talk.aheadReturned(.answer)
                case .wait(let pause): self.talk.aheadReturned(.wait, pause: pause)
                case .first, .result: break         // the first song is part of the result, too
                }
            }
            // over without a word: it will all be sent again in a moment
            if !Task.isCancelled { self.talk.aheadReturned(.failed) }
        }
    }

    private func dropAhead() {
        ahead?.cancel()
        ahead = nil
        early = nil
    }

    /// Nothing more was said, so that was the whole request.
    private func useAhead(_ r: Talk.Recording) {
        let request = Request(recording: r, source: "mic")
        guard let e = early else { return send(request) }
        start(request)
        answerIsHere(e.times, music: e.answer.startsMusic)
        apply(e.answer)
    }

    // MARK: how long it took

    private static func ms(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) * 1000).rounded()) }

    private func answerIsHere(_ t: ResponseTimes, music: Bool) {
        let now = Date()
        times = t
        times?.wordToAnswer = lastWord.map { Self.ms($0, now) }
        if music { answeredAt = now } else { reportTimes() }
    }

    private func soundStarted() {
        guard let at = answeredAt else { return }
        let now = Date()
        answeredAt = nil
        times?.sound = Self.ms(at, now)
        times?.data = player.steps.data.map { Self.ms(at, $0) }
        times?.ready = player.steps.ready.map { Self.ms(at, $0) }
        times?.playing = player.steps.playing.map { Self.ms(at, $0) }
        times?.wordToSound = lastWord.map { Self.ms($0, now) }
        reportTimes()
    }

    private func reportTimes() {
        guard let t = times else { return }
        var values = t.report
        if !talk.microphone.cutsWork { values["cuts_fail"] = 1 }
        // what kind of sound the car gets; no names of devices
        values["output"] = AudioSession.output?.rawValue ?? "none"
        values["hz"] = Int(AVAudioSession.sharedInstance().sampleRate)
        values["channels"] = AVAudioSession.sharedInstance().outputNumberOfChannels
        // what the car holds back before it is heard
        values["latency_ms"] = Int(AVAudioSession.sharedInstance().outputLatency * 1000)
        if t.microphone != nil { values["rest_ms"] = session.restTook }
        values["feed"] = player.feedWorks ? 1 : 0
        dj.metrics(values)
    }
    private func fail(_ e: AppError, heard: String?) {
        connection.report(e)
        talk.answered(ok: false)
        show(Card(heard: heard, text: e.errorDescription ?? "Something went wrong.", problem: e, retry: lastRequest != nil))
    }

    // MARK: answers

    private func apply(_ a: Answer, asked: String? = nil, spoken: Bool = true) {
        talk.answered(ok: true)
        let queue = a.queue
        switch a.replace {
        case .now:
            if let f = firstID, a.ids.first == f, player.current?.id == f {
                player.replaceUpcoming(Array(queue.dropFirst()), long: a.long)      // the early song goes on
            } else if queue.isEmpty {
                if a.intent == "skip" { player.next() }
            } else {
                player.start(queue, index: a.startIndex, startAt: a.startAt, long: a.long)
            }
        case .afterCurrent:
            player.replaceUpcoming(queue)
        case .append:
            player.append(queue)
        case .nothing:
            if a.action == nil && a.intent == "stop" { player.pause() }     // version 1 of the service
        }
        firstID = nil
        if let action = a.action { perform(action) }
        if (a.replace == .now || a.replace == .afterCurrent) && !queue.isEmpty {
            mix = Mix(title: a.title.isEmpty ? mix.title : a.title, kind: a.kind, summary: a.summary)
        }
        let words = a.heard ?? asked
        if let words, a.replace == .now, !queue.isEmpty { settings.remember(request: words) }
        if !a.summary.isEmpty || !a.choices.isEmpty || a.undo {
            show(Card(heard: words, text: a.summary, choices: a.choices, request: a.request, undo: a.undo))
        }
        if spoken, let say = a.say, !say.isEmpty { announce(say, answer: a) }
        saveSoon()
    }

    private func announce(_ text: String, answer a: Answer) {
        switch settings.speak {
        case .everything: speaker.say(text)
        case .mixes: if a.replace == .now || a.isReply { speaker.say(text) }
        case .off: break
        }
    }

    private func perform(_ action: PlayerAction) {
        switch action {
        case .next: player.next()
        case .previous: player.previous()
        case .restart: player.restart()
        case .pause: player.pause()
        case .resume: player.play()
        case .shuffle: player.shuffleUpcoming()
        case .seekTo(let s): player.seek(to: s)
        case .seekBy(let s): player.skip(by: s)
        case .sleep(let minutes): player.setSleep(minutes: minutes)
        case .speed(let rate): player.setSpeed(rate)
        case .volume(let by): say("Volume \(player.changeVolume(by: by))%")
        case .volumeTo(let level): say("Volume \(player.setVolume(to: level))%")
        }
        if case .shuffle = action { queueEdited() }
    }

    /// Something was tapped: play a whole album, mix, book, station …
    func play(_ item: Item, track: String? = nil, shuffle: Bool = false, restart: Bool = false) {
        run(title: item.title) { try await self.dj.play(item, track: track, shuffle: shuffle, restart: restart) }
    }

    /// A song from a search: that one first, then music like it.
    func playSong(_ t: Track) {
        run(title: t.title) {
            do {
                return try await self.dj.playSong(t.id)
            } catch let e where !AppError.from(e).isConnection {
                var a = Answer()            // a DJ that only knows whole items: just the song
                a.replace = .now
                a.ids = [t.id]
                a.tracks = [t]
                a.title = t.title
                return a
            }
        }
    }

    func choose(_ item: Item) {
        guard let request = card?.request else { return play(item) }
        run(title: item.title) { try await self.dj.correct(request: request, to: item) }
    }

    func undo() {
        run(title: nil) { try await self.dj.undo() }
    }

    /// A tap that the DJ answers like a request, but quietly.
    private func run(title: String?, _ call: @escaping () async throws -> Answer) {
        Haptics.tap(settings)
        working?.cancel()
        speaker.stop()
        hideCard()
        talk.beginWorking(on: title)
        working = Task {
            do {
                let a = try await call()
                guard !Task.isCancelled else { return }
                guard !a.stale else { return talk.forget() }
                apply(a, spoken: false)
                hideCard(after: 6)
            } catch {
                guard !Task.isCancelled else { return }
                lastRequest = nil
                fail(AppError.from(error), heard: nil)
            }
        }
    }

    private func askForMore() {
        guard !askingMore, settings.isConfigured, player.current != nil, !player.long else { return }
        askingMore = true
        Task {
            if let a = try? await dj.more(), !a.ids.isEmpty { player.append(a.queue) }
            // not again at once when there is nothing more
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            askingMore = false
        }
    }

    // MARK: hearts, "never again", the queue

    func toggleLike() {
        guard let t = player.current else { return }
        like(t, !t.liked)
    }

    private func like(_ t: Track, _ liked: Bool) {
        Haptics.tap(settings)
        player.setLiked(t.id, liked)
        say(liked ? "Added to your favorites" : "Removed from your favorites")
        Task {
            do {
                try await dj.like(t.id, liked)
            } catch AppError.unsupported {
                try? await navidrome.star(t.id, liked)      // an older DJ: straight to Navidrome
            } catch {
                player.setLiked(t.id, !liked)
                say("Couldn't save that: no connection to home")
            }
        }
    }

    func dislikeCurrent() {
        if let t = player.current { dislike(t) }
    }

    private func dislike(_ t: Track) {
        Haptics.tap(settings)
        Task {
            let a = try? await dj.dislike(t.id)
            say(a == nil ? "Skipped" : "You won't hear that one again")
            if let a, !a.queue.isEmpty, a.replace == .now {
                player.start(a.queue, index: a.startIndex, startAt: a.startAt, long: a.long)
            } else {
                if let a, !a.queue.isEmpty, a.replace == .afterCurrent { player.replaceUpcoming(a.queue) }
                if player.current?.id == t.id { player.next() }
            }
        }
    }

    func playNext(_ tracks: [Track]) {
        player.playNext(tracks)
        queueEdited()
        say(tracks.count == 1 ? "Plays next" : "\(tracks.count) songs play next")
    }

    /// The listener changed the queue by hand.
    func queueEdited() { dj.queue(player.queue.ids, index: max(0, player.queue.index)) }

    func playSaved() { Task { await playSavedSongs() } }

    func playSavedSongs() async {
        let songs = await player.songs.saved()
        guard !songs.isEmpty else { return say("No songs saved on this phone yet") }
        let music = songs.filter { $0.kind == .song }
        player.start((music.isEmpty ? songs : music).shuffled())
        mix = Mix(title: "Saved on this phone", kind: "songs", summary: "")
        hideCard()
    }

    // MARK: cards and notices

    private func show(_ c: Card) {
        card = c
        cardTimer?.cancel()
        // time to read; longer when there is something to choose
        let seconds: UInt64 = c.problem != nil ? 60 : c.choices.isEmpty ? 14 : 30
        cardTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if !Task.isCancelled, self?.card?.id == c.id { self?.card = nil }
        }
    }

    func hideCard(after seconds: Double = 0) {
        cardTimer?.cancel()
        guard seconds > 0 else {
            card = nil
            return
        }
        let id = card?.id
        cardTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if !Task.isCancelled, self?.card?.id == id { self?.card = nil }
        }
    }

    /// Shows the DJ's last line again.
    func showMix() {
        guard card == nil, !mix.summary.isEmpty else { return hideCard() }
        show(Card(text: mix.summary))
    }

    func say(_ text: String) {
        notice = text
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func playVoiceSample() { speaker.say("Easy downtempo grooves for the ride home. Sit back, I've got you.") }

    // MARK: remember the queue

    private struct Saved: Codable {
        var queue: PlayQueue
        var position: Double
        var long: Bool
        var mix: Mix
    }

    private static let stateFile: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(AppEnvironment.isTest ? "queue-test.json" : "queue.json")
    }()

    private func saveSoon() {
        guard saveTimer == nil else { return }
        saveTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self?.saveTimer = nil
            self?.save()
        }
    }

    private func save() {
        let s = Saved(queue: player.queue, position: player.clock.elapsed, long: player.long, mix: mix)
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: Self.stateFile, options: .atomic)
    }

    private func restore() {
        if AppEnvironment.overrides["CARDJ_RESET"] == "1" { try? FileManager.default.removeItem(at: Self.stateFile) }
        guard let data = try? Data(contentsOf: Self.stateFile), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        mix = s.mix
        player.restore(s.queue, position: s.position, long: s.long)
    }

    /// A new installation knows no queue; the DJ still does.
    private func showLastQueue() async {
        guard player.current == nil, let s = try? await dj.lastQueue(), !s.queue.isEmpty, player.current == nil, talk.phase == .idle else { return }
        mix = Mix(title: s.title, kind: s.kind, summary: s.summary)
        let queue = PlayQueue(s.queue, at: s.index)
        player.restore(queue, position: s.startAt ?? queue.current?.track.resume ?? 0, long: s.long)
    }

    // MARK: settings

    /// Both servers, in plain words: (name, working?, explanation).
    func testConnection() async -> [(name: String, ok: Bool, text: String)] {
        var out: [(name: String, ok: Bool, text: String)] = []
        do {
            let h = try await dj.health()
            _ = try await dj.voices()           // this one needs the token
            out.append(("DJ", true, "\(h.tracks.formatted()) songs ready"))
        } catch {
            out.append(("DJ", false, AppError.from(error).errorDescription ?? ""))
        }
        do {
            try await navidrome.ping()
            out.append(("Navidrome", true, "Signed in as \(settings.username)"))
        } catch {
            out.append(("Navidrome", false, AppError.from(error).errorDescription ?? ""))
        }
        await connection.check()
        return out
    }

    func voices() async -> [DJVoice] { (try? await dj.voices()) ?? [] }
}
