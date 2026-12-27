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
}

/// How long the last request took, in milliseconds.
struct ResponseTimes: Equatable {
    var listening: Int?
    var tapToSend: Int?
    var heard: Int?
    var answer: Int?
    var sound: Int?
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
    private let session = AudioSession()

    @Published private(set) var mix = Mix()
    @Published var card: Card?
    @Published var sheet: Sheet?
    /// A short confirmation at the bottom ("Added to the queue").
    @Published private(set) var notice: String?
    @Published private(set) var times: ResponseTimes?

    /// The request being worked on, kept so that it can be sent again.
    private struct Request {
        var text: String?
        var audio: Data?
        var source: String
        var listening: Double?
        var ended = Date()
    }

    private var lastRequest: Request?
    private var working: Task<Void, Never>?
    private var firstID: String?
    private var askingMore = false
    private var answeredAt: Date?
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
        talk = Talk(settings: settings)
        library = Library(settings: settings, connection: connection)
        speaker = Speaker(settings: settings)
        connectParts()
        restore()
    }

    private func connectParts() {
        player.onTrackStarted = { [weak self] t in self?.dj.played(t.id) }
        player.onQueueLow = { [weak self] in self?.askForMore() }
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
                self.speaker.stop()
                self.dj.warm()
                self.player.duck(to: 0, over: 0)
            case .low: self.player.duck(to: 0.35, over: 0.3)
            case .normal: self.player.duck(to: 1, over: 0.3)
            }
        }
        talk.onRecording = { [weak self] data, seconds in
            self?.send(Request(audio: data, source: "mic", listening: seconds))
        }
        talk.onProblem = { [weak self] text in self?.show(Card(text: text)) }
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

    func becameActive() {
        session.activate()
        talk.microphone.prepare()
        guard settings.isConfigured else {
            if sheet == nil { sheet = .setup }
            return
        }
        dj.warm()
        Task {
            await connection.check()
            await library.refresh()
            await showLastQueue()
        }
        if sheet == nil, settings.seenVersion != AppEnvironment.version, !AppEnvironment.isTest || AppEnvironment.overrides["CARDJ_NEWS"] == "1" {
            sheet = .whatsNew
        }
    }

    func wentToBackground() {
        if talk.isListening { talk.cancel() }
        talk.microphone.discard()
        save()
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
        UIApplication.shared.isIdleTimerDisabled = awake && player.isPlaying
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
        talk.beginWorking(on: text)
        send(Request(text: text, source: "siri"), spoken: false)
        await working?.value
        return card?.text ?? "Done."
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
        working?.cancel()
        lastRequest = request
        firstID = nil
        hideCard()
        speaker.stop()
        working = Task { await run(request, spoken: spoken) }
    }

    private func run(_ request: Request, spoken: Bool) async {
        let sent = Date()
        var t = ResponseTimes(listening: request.listening.map { Int($0 * 1000) }, tapToSend: Self.ms(request.ended, sent))
        var done = false
        // over a bad connection the request is tried again for a few seconds before giving up
        for wait in [0, 1, 2, 4] as [UInt64] {
            if wait > 0 { try? await Task.sleep(nanoseconds: wait * 1_000_000_000) }
            if Task.isCancelled { return }
            do {
                var received = false
                try await dj.command(text: request.text, audio: request.audio,
                                     context: .init(nowPlaying: player.current?.id, position: player.clock.elapsed, source: request.source)) { [weak self] e in
                    guard let self, !Task.isCancelled else { return }
                    received = true
                    switch e {
                    case .heard(let words):
                        t.heard = Self.ms(sent, Date())
                        self.talk.heard = words
                    case .first(let track, let title):
                        t.answer = Self.ms(sent, Date())
                        self.answeredAt = Date()
                        self.firstID = track.id
                        if let title { self.mix = Mix(title: title, summary: "") }
                        self.player.start([track])
                        self.talk.musicStarted()
                    case .result(let a):
                        guard !a.stale else {
                            done = true
                            self.talk.forget()
                            return
                        }
                        if t.answer == nil {
                            t.answer = Self.ms(sent, Date())
                            self.answeredAt = Date()
                        }
                        done = true
                        self.times = t
                        self.apply(a, asked: request.text, spoken: spoken)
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

    private static func ms(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) * 1000).rounded()) }

    private func soundStarted() {
        guard let at = answeredAt else { return }
        answeredAt = nil
        times?.sound = Self.ms(at, Date())
        guard let t = times else { return }
        var values: [String: Any] = ["what": "request"]
        values["listening"] = t.listening
        values["tap_to_send"] = t.tapToSend
        values["send_to_heard"] = t.heard
        values["send_to_answer"] = t.answer
        values["answer_to_sound"] = t.sound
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
        case .volume(let by): player.changeVolume(by: by)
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

    func playSaved() {
        Task {
            let songs = await player.songs.saved()
            guard !songs.isEmpty else { return say("No songs saved on this phone yet") }
            let music = songs.filter { $0.kind == .song }
            player.start((music.isEmpty ? songs : music).shuffled())
            mix = Mix(title: "Saved on this phone", kind: "songs", summary: "")
            hideCard()
        }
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
