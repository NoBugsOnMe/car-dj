import AVFoundation
import MediaPlayer
import UIKit

/// The position in the current song. Separate from the player, so only what shows the time redraws twice a second.
@MainActor
final class PlayClock: ObservableObject {
    @Published fileprivate(set) var elapsed: Double = 0
    @Published fileprivate(set) var duration: Double = 0

    var fraction: Double { duration > 0 ? min(1, max(0, elapsed / duration)) : 0 }
}

/// Plays the queue: AVQueuePlayer with the current song and the next one loaded, songs fetched ahead (SongStore),
/// now-playing info and remote commands for the car's screen and the steering-wheel buttons.
@MainActor
final class Player: ObservableObject {
    enum Status: Equatable {
        case stopped, paused, loading, playing
        /// Home can't be reached and nothing is saved: goes on by itself when the connection is back.
        case waiting
    }

    enum Sleep: Equatable {
        case at(Date)
        case afterTrack
    }

    @Published private(set) var queue = PlayQueue()
    @Published private(set) var status = Status.stopped
    /// A DJ mix or spoken word: 15 / 30 s buttons, the position is remembered.
    @Published private(set) var long = false
    @Published private(set) var artwork: UIImage?
    @Published private(set) var sleep: Sleep?
    let clock = PlayClock()

    var onTrackStarted: ((Track) -> Void)?
    var onQueueLow: (() -> Void)?
    /// "Next" at the end of a DJ mix.
    var onAnotherMix: (() -> Void)?
    /// Track, position, duration: every 15 s of long items, and when one is paused or left.
    var onProgress: ((Track, Double, Double) -> Void)?
    /// Something worth saving changed.
    var onChange: (() -> Void)?
    /// First sound after a new request (for the response times).
    var onSound: (() -> Void)?
    /// The way there: the stream begins to arrive, AVPlayer has enough of it, AVPlayer says that it plays.
    private(set) var steps: (data: Date?, ready: Date?, playing: Date?) = (nil, nil, nil)
    var onLike: ((Track, Bool) -> Void)?
    var onDislike: ((Track) -> Void)?
    /// Previous pressed twice quickly on the steering wheel.
    var onTalk: (() -> Void)?

    let songs: SongStore
    private let settings: Settings
    private let connection: Connection
    private let av = AVQueuePlayer()

    /// An AVPlayerItem and what it plays. `offset`: where in the song the audio we asked for begins.
    private struct Loaded {
        let item: AVPlayerItem
        let asset: AVURLAsset
        let entry: UUID
        let offset: Double
        let local: Bool
        /// dB, see AudioTap.
        let gain: Double
        /// What the DJ says about the end of the audible part, in seconds of the item.
        let end: Double?
        /// How a stream gets to AVPlayer; nil for files, and when it plays the stream directly.
        let feed: StreamFeed?
        var seek: Double
        /// The feed has received everything.
        var arrived = false
    }

    private var loaded: [ObjectIdentifier: Loaded] = [:]
    private var itemWatch: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var watches: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    /// The listener wants music: play as soon as there is something to play.
    private var wantsPlay = false
    /// Restored after a start of the app: loaded when play is pressed.
    private var resumeAt: Double?
    /// The queue ran out (or "next" was pressed on its last song): go on as soon as more songs arrive.
    private var goOnWithMore = false
    private var attempts = 0
    /// How often AVPlayer couldn't make anything of a feed although there was enough data.
    private var feedFailures = 0
    /// Loading must not take forever, and iOS must not put the app to sleep in the background while it is silent.
    private var patience: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid
    /// A jump in a stream is about to happen.
    private var jump: Task<Void, Never>?
    private var awaitingSound = false
    private var startedID: UUID?
    private var lastProgress = Date.distantPast
    private var detailsAsked: Set<String> = []
    private var artworkID: String?
    private var lastPrevious = Date.distantPast
    private var pendingPrevious: Task<Void, Never>?
    private var level: Float = 1
    private var ducking: Float = 1
    private var fade: Task<Void, Never>?
    private var prefetching: Task<Void, Never>?
    private var revival: Task<Void, Never>?

    private var subsonic: Subsonic { Subsonic(settings: settings) }

    init(settings: Settings, connection: Connection) {
        self.settings = settings
        self.connection = connection
        songs = SongStore(limit: Int64(settings.cacheLimitGB) << 30)
        av.actionAtItemEnd = .advance
        watches = [
            av.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.currentItemChanged() }
            },
            av.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.statusChanged() }
            },
        ]
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            Task { @MainActor in self?.itemFailed(item) }
        }
        center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            Task { @MainActor in self?.itemEnded(item) }
        }
        setUpRemoteCommands()
        Task { [songs] in
            await songs.tellWhenSaved { [weak self] id in Task { @MainActor in self?.songSaved(id) } }
        }
    }

    // MARK: what is on

    var current: Track? { queue.current?.track }
    var isPlaying: Bool { status == .playing || status == .loading || status == .waiting }
    /// Meant to play, even if iOS has just paused it for a call.
    var isMeantToPlay: Bool { wantsPlay }
    var isSpoken: Bool { long && current?.kind == .spoken }
    var speed: Double { isSpoken ? settings.spokenSpeed : 1 }

    // MARK: changing the queue

    /// Something new: play it from the first song (or `index`), `startAt` seconds in.
    func start(_ tracks: [Track], index: Int = 0, startAt: Double? = nil, long: Bool = false) {
        leaveLongItem()
        queue = PlayQueue(tracks, at: index)
        self.long = long
        resumeAt = nil
        attempts = 0
        goOnWithMore = false
        guard !tracks.isEmpty else {
            stop()
            return
        }
        awaitingSound = true
        steps = (nil, nil, nil)
        if level < 0.1 { setVolume(to: 1) }         // whoever asks for music wants to hear it
        load(from: startAt)
        play()
        queueChanged()
    }

    /// Keep the current song, then these.
    func replaceUpcoming(_ tracks: [Track], long: Bool? = nil) {
        guard queue.current != nil else { return start(tracks, long: long ?? false) }
        queue.replaceUpcoming(tracks)
        if let long { self.long = long }
        if goOnWithMore, queue.next != nil { return play(at: queue.index + 1) }
        loadNext()
        queueChanged()
    }

    func append(_ tracks: [Track]) {
        let wasEmpty = queue.current == nil
        queue.append(tracks)
        if goOnWithMore, queue.next != nil { return play(at: queue.index + 1) }
        if wasEmpty {
            load(from: nil)
            play()
        } else {
            loadNext()
        }
        queueChanged()
    }

    func playNext(_ tracks: [Track]) {
        guard queue.current != nil else { return start(tracks) }
        queue.insertNext(tracks)
        loadNext()
        queueChanged()
    }

    func moveUpcoming(from: IndexSet, to: Int) {
        queue.moveUpcoming(from: from, to: to)
        loadNext()
        queueChanged()
    }

    func remove(_ entries: Set<UUID>) {
        queue.remove(entries)
        loadNext()
        queueChanged()
    }

    func removeUpcoming() {
        queue.removeUpcoming()
        loadNext()
        queueChanged()
    }

    func shuffleUpcoming() {
        queue.shuffleUpcoming()
        loadNext()
        queueChanged()
    }

    /// Fills the queue without playing (after a start of the app).
    func restore(_ saved: PlayQueue, position: Double, long: Bool) {
        guard saved.current != nil else { return }
        queue = saved
        self.long = long
        resumeAt = position
        status = .paused
        clock.elapsed = position
        clock.duration = saved.current?.track.duration ?? 0
        queueChanged(quietly: true)
    }

    // MARK: transport

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard queue.current != nil else { return }
        wantsPlay = true
        if currentLoaded == nil {
            let at = resumeAt
            resumeAt = nil
            load(from: at)
        } else if currentLoaded?.item.status == .failed {
            load(from: clock.elapsed)       // the connection went away during a long pause
        }
        tellStarted()
        av.defaultRate = Float(speed)
        // a new item is started in `itemStatusChanged`: when it has its audio tap and is at the right place
        if let l = currentLoaded, l.item.status != .readyToPlay || l.seek > 0 {
            setStatus(.loading)
        } else {
            av.play()
        }
        statusChanged()
    }

    func pause() {
        wantsPlay = false
        goOnWithMore = false
        av.pause()
        // at once: AVPlayer reports it a moment later, and not at all when nothing was playing yet
        if queue.current != nil { setStatus(.paused) }
        reportProgress(force: true)
        onChange?()
    }

    func stop() {
        wantsPlay = false
        av.pause()
        unloadAll()
        clock.elapsed = 0
        clock.duration = 0
        setStatus(.stopped)
        updateNowPlaying()
    }

    func next() {
        guard queue.next != nil else {
            if !long {
                // the last song: go on as soon as the DJ has more
                goOnWithMore = true
                onQueueLow?()
            } else if current?.kind == .mix {
                onAnotherMix?()         // a mix stands alone; after a book comes nothing
            }
            return
        }
        play(at: queue.index + 1)
    }

    func previous() {
        if clock.elapsed > 4 || queue.index <= 0 { return restart() }
        play(at: queue.index - 1)
    }

    func restart() {
        seek(to: startOfSong(queue.current?.track))
        if !isPlaying { play() }
    }

    func play(at index: Int) {
        leaveLongItem()
        // the song after this one is usually loaded already: then it starts at once
        let isThere = index == queue.index + 1 && loaded.values.contains { $0.entry == queue.next?.id && $0.item.status == .readyToPlay && $0.seek == 0 }
        guard queue.go(to: index) else { return }
        resumeAt = nil
        attempts = 0
        goOnWithMore = false
        if isThere {
            av.advanceToNextItem()
            clock.elapsed = 0
            clock.duration = queue.current?.track.duration ?? 0
            loadNext()
        } else {
            load(from: nil)
        }
        play()
        queueChanged()
    }

    func seek(to seconds: Double) {
        guard queue.current != nil else { return }
        let length = clock.duration
        let t = max(0, length > 0 ? min(seconds, length - 1) : seconds)
        clock.elapsed = t
        guard let l = currentLoaded else {
            resumeAt = t
            return
        }
        if !l.local {
            // One can't move around in a converted stream: AVFoundation takes that for its end. Navidrome makes a new one that
            // begins there (or the song is on the phone by now). Several quick presses of "+30 s" are one jump.
            jump?.cancel()
            jump = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                self.load(from: t)
                if self.wantsPlay { self.play() }
            }
        } else if l.item.status == .readyToPlay {
            l.item.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.updateNowPlaying() }
            }
        } else {
            var later = l               // AVFoundation refuses to move an item that isn't ready: as soon as it is
            later.seek = max(0.01, t)
            loaded[ObjectIdentifier(l.item)] = later
        }
        updateNowPlaying()
        onChange?()
    }

    func skip(by seconds: Double) { seek(to: clock.elapsed + seconds) }

    func setSpeed(_ s: Double) {
        settings.spokenSpeed = min(2.5, max(0.5, s))
        av.defaultRate = Float(speed)
        if av.timeControlStatus != .paused { av.rate = Float(speed) }
        updateNowPlaying()
    }

    func setLiked(_ id: String, _ liked: Bool) {
        queue.update(id) { $0.liked = liked }
        updateFeedback()
        onChange?()
    }

    // MARK: volume (the listener's, the DJ talking over the music, silence while recording)

    /// Relative to the volume of the phone and the car, which an app can't change. Returns the new level in percent.
    @discardableResult
    func changeVolume(by delta: Double) -> Int { setVolume(to: max(0.1, Double(level) + delta)) }

    @discardableResult
    func setVolume(to new: Double) -> Int {
        level = Float(min(1, max(0, new)))
        applyVolume(over: 0.3)
        return Int((level * 100).rounded())
    }

    /// 1 = normal, 0.25 = under the DJ's voice, 0 = silent for the microphone.
    func duck(to factor: Float, over seconds: Double) {
        guard ducking != factor else { return }
        ducking = factor
        applyVolume(over: seconds)
    }

    private func applyVolume(over seconds: Double) {
        fade?.cancel()
        let to = level * ducking, from = av.volume
        guard seconds > 0.05, abs(to - from) > 0.01 else {
            av.volume = to
            return
        }
        fade = Task { [weak self] in
            let steps = 10
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1e9))
                guard !Task.isCancelled else { return }
                self?.av.volume = from + (to - from) * Float(i) / Float(steps)
            }
        }
    }

    // MARK: sleep timer

    /// Minutes from now; 0 = after this song; below 0 = off.
    func setSleep(minutes: Int) {
        sleep = minutes < 0 ? nil : minutes == 0 ? .afterTrack : .at(Date().addingTimeInterval(Double(minutes) * 60))
        av.actionAtItemEnd = sleep == .afterTrack ? .pause : .advance
    }

    private func fallAsleep() {
        sleep = nil
        av.actionAtItemEnd = .advance
        fade?.cancel()
        fade = Task { [weak self] in
            guard let self else { return }
            let from = self.av.volume
            for i in 1...40 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                self.av.volume = from * (1 - Float(i) / 40)
            }
            self.pause()
            self.av.volume = self.level * self.ducking
        }
    }

    // MARK: loading songs into AVQueuePlayer

    /// The item of the current song. Not `av.currentItem`: that is still nil for a moment after an item was put in.
    private var currentLoaded: Loaded? { loaded.values.first { $0.entry == queue.current?.id } }

    /// Where a song begins when it is played from the start: after the silence.
    private func startOfSong(_ t: Track?) -> Double {
        guard settings.skipSilence, let s = t?.start, s > 0.4, s < 30 else { return 0 }
        return s
    }

    private func make(_ entry: PlayQueue.Entry, from position: Double?) -> Loaded? {
        let t = entry.track
        let begin = position ?? startOfSong(t)
        let asset: AVURLAsset, offset: Double, local: Bool
        var feed: StreamFeed?
        if let file = songs.localURL(t.id) {
            asset = AVURLAsset(url: file)
            offset = 0
            local = true
        } else {
            // In the middle: Navidrome cuts off what comes before, in whole seconds. The DJ asks Navidrome for the same stream
            // when it picks a song, so the conversion is already under way; that only helps if nothing differs, so a short
            // silence at the beginning stays.
            offset = begin >= (position == nil ? 3 : 1) ? begin.rounded(.down) : 0
            let kbps = connection.metered ? settings.cellularQuality : 256
            guard let whole = subsonic.streamURL(t.id, kbps: kbps), let url = subsonic.streamURL(t.id, kbps: kbps, offset: offset) else { return nil }
            if attempts == 0 && feedWorks {
                feed = StreamFeed(url: whole, offset: Int(offset), duration: t.duration, kbps: kbps, ahead: long ? 600 : nil) { [weak self] file, seconds in
                    Task { @MainActor in
                        if let self { self.arrived(entry, file, offset: offset, seconds: seconds) } else { try? FileManager.default.removeItem(at: file) }
                    }
                }
            }
            // directly: the stream is plain AAC without a file extension, so AVFoundation has to be told the type
            asset = feed?.asset ?? AVURLAsset(url: url, options: ["AVURLAssetOutOfBandMIMETypeKey": "audio/aac"])
            local = false
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = long ? 600 : 300          // dead zones; a whole song is only a few megabytes
        item.audioTimePitchAlgorithm = t.kind == .spoken ? .timeDomain : .spectral
        var end: Double?
        if settings.skipSilence, let e = t.end, e > begin + 20, t.duration - e > 1.5 { end = e + 0.2 - offset }
        // after the song a feed only has silence
        if let e = end ?? (feed == nil ? nil : t.duration - offset) { item.forwardPlaybackEndTime = CMTime(seconds: e, preferredTimescale: 600) }
        let id = ObjectIdentifier(item)
        let l = Loaded(item: item, asset: asset, entry: entry.id, offset: offset, local: local, gain: settings.evenLoudness ? t.gain ?? 0 : 0,
                       end: end, feed: feed, seek: local && begin > 0.25 ? begin : 0)
        loaded[id] = l
        itemWatch[id] = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }
        return l
    }

    /// AVPlayer gets streams through a `StreamFeed`, unless that has turned out not to work on this phone.
    var feedWorks: Bool { feedFailures < 2 }

    /// A stream has been received completely.
    private func arrived(_ entry: PlayQueue.Entry, _ file: URL, offset: Double, seconds: Double) {
        if let id = loaded.first(where: { $0.value.entry == entry.id })?.key, var l = loaded[id] {
            l.arrived = true
            loaded[id] = l
            // now it is known exactly where the sound ends
            l.item.forwardPlaybackEndTime = CMTime(seconds: min(l.end ?? .infinity, seconds), preferredTimescale: 600)
        }
        if offset == 0 {
            Task { await songs.adopt(file, as: entry.track) }
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        prefetch()
    }

    /// Loudness and the visualizer have to be in place before AVPlayer sees the item (`insert`): it may ignore them later.
    private func prepare(_ l: Loaded, then insert: @escaping @MainActor (Player) -> Void) {
        Task { [weak self] in
            let track = try? await l.asset.loadTracks(withMediaType: .audio).first
            guard let self, self.loaded[ObjectIdentifier(l.item)] != nil else { return }        // no longer wanted
            if let track { l.item.audioMix = AudioTap.shared.audioMix(for: track, gain: l.gain) }
            insert(self)        // even without a track: the item then says what is wrong
        }
    }

    private func unloadAll() {
        AudioTap.shared.clear()
        av.pause()              // otherwise the next item would start by itself, before it is ready for it
        av.removeAllItems()
        loaded.values.forEach { $0.feed?.close() }
        loaded.removeAll()
        itemWatch.removeAll()
    }

    /// (Re)loads the current song from `position`, and the next one behind it.
    private func load(from position: Double?) {
        jump?.cancel()
        jump = nil
        unloadAll()
        guard let e = queue.current, let l = make(e, from: position) else { return }
        clock.elapsed = l.offset + l.seek
        clock.duration = e.track.duration
        watchLoading()
        prepare(l) { p in
            p.av.insert(l.item, after: nil)
            p.loadNext()
        }
        prefetchSoon()
    }

    /// Makes sure the song after the current one is the one in the queue.
    private func loadNext() {
        guard let cur = currentLoaded?.item, av.items().contains(cur) else { return }
        for l in loaded.values where l.item !== cur && l.entry != queue.next?.id {
            if av.items().contains(l.item) { av.remove(l.item) }
            forget(l.item)
        }
        guard let n = queue.next, !loaded.values.contains(where: { $0.entry == n.id }) else { return }
        // It is fetched as soon as this one has arrived, and comes in then (`songSaved`): two at a time would only slow this one down.
        if feedWorks && songs.localURL(n.track.id) == nil { return }
        guard let l = make(n, from: nil) else { return }
        prepare(l) { p in
            if p.queue.next?.id == l.entry, p.av.canInsert(l.item, after: cur) { p.av.insert(l.item, after: cur) } else { p.forget(l.item) }
        }
    }

    private func forget(_ item: AVPlayerItem) {
        loaded[ObjectIdentifier(item)]?.feed?.close()
        loaded[ObjectIdentifier(item)] = nil
        itemWatch[ObjectIdentifier(item)] = nil
    }

    private var nextLoaded: Loaded? { loaded.values.first { $0.entry == queue.next?.id } }
    /// The next song will play without a connection.
    var nextIsSaved: Bool { nextLoaded?.local ?? false }

    /// A song has arrived on the phone. When it is the next one, it plays from here and not from the stream prepared earlier:
    /// there may be no connection when its turn comes.
    private func songSaved(_ id: String) {
        guard queue.next?.track.id == id else { return }
        if let l = nextLoaded {
            guard !l.local else { return }
            if av.items().contains(l.item) { av.remove(l.item) }
            forget(l.item)
        }
        loadNext()
    }

    // MARK: AVFoundation's news

    private func itemStatusChanged(_ item: AVPlayerItem) {
        let id = ObjectIdentifier(item)
        diary("item \(item.status.rawValue) \(item.error.map { "\($0)" } ?? "") known \(loaded[id] != nil)")
        guard var l = loaded[id] else { return }
        switch item.status {
        case .readyToPlay:
            if awaitingSound, steps.ready == nil, l.entry == queue.current?.id { steps.ready = Date() }
            if l.seek > 0 {
                let to = l.seek
                l.seek = 0
                loaded[id] = l
                item.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, item === self.currentLoaded?.item, self.wantsPlay else { return }
                        self.av.playImmediately(atRate: Float(self.speed))
                    }
                }
            } else if l.entry == queue.current?.id, wantsPlay, av.timeControlStatus != .playing {
                // the first seconds are here: start now instead of waiting for a long buffer
                av.playImmediately(atRate: Float(speed))
            }
        case .failed:
            itemFailed(item)
        default:
            break
        }
    }

    private func currentItemChanged() {
        guard let item = av.currentItem, let l = loaded[ObjectIdentifier(item)], queue.current?.id != l.entry else { return }
        if long, let t = current { onProgress?(t, clock.duration, clock.duration) }      // heard to the end
        guard queue.advance(to: l.entry) else { return }
        attempts = 0
        clock.elapsed = l.offset
        clock.duration = queue.current?.track.duration ?? 0
        av.defaultRate = Float(speed)
        loadNext()
        queueChanged()
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        guard let item, let l = loaded[ObjectIdentifier(item)], l.entry == queue.current?.id else { return }
        if brokeOff(l) {
            recover()
        } else if sleep == .afterTrack {
            sleep = nil
            av.actionAtItemEnd = .advance
            wantsPlay = false
            av.pause()
            if let t = current, long { onProgress?(t, clock.duration, clock.duration) }
            if queue.go(to: queue.index + 1) {
                unloadAll()
                resumeAt = 0
                clock.elapsed = 0
                clock.duration = queue.current?.track.duration ?? 0
                queueChanged()
            }
            statusChanged()
        } else if queue.next == nil {
            if let t = current, long { onProgress?(t, clock.duration, clock.duration) }
            wantsPlay = false
            goOnWithMore = !long
            av.pause()
            unloadAll()
            resumeAt = 0
            clock.elapsed = 0
            setStatus(.paused)
            onQueueLow?()
        } else if !av.items().contains(where: { loaded[ObjectIdentifier($0)]?.entry == queue.next?.id }) {
            play(at: queue.index + 1)       // the next song hasn't got that far yet
        }
    }

    /// The stream ended long before the song does: the connection broke.
    private func brokeOff(_ l: Loaded) -> Bool {
        guard !l.local else { return false }
        let end = l.item.forwardPlaybackEndTime
        let planned = end.isValid ? l.offset + end.seconds : clock.duration
        return planned - clock.elapsed > max(30, planned * 0.1)
    }

    /// A song that can't be played: try again from the same place, then find out whether it is the song or the connection.
    private func itemFailed(_ item: AVPlayerItem?) {
        guard let item, let l = loaded[ObjectIdentifier(item)] else { return }
        guard l.entry == queue.current?.id else {
            // the next song didn't load ahead of time: it gets its chance when it is due
            av.remove(item)
            forget(item)
            return
        }
        if l.local, let id = current?.id { Task { await songs.remove(id) } }     // a damaged file: stream it instead
        recover()
    }

    private func recover() {
        diary("recover, attempt \(attempts), at \(clock.elapsed), received \(currentLoaded?.feed?.received ?? -1)")
        guard queue.current != nil, wantsPlay else { return }
        attempts += 1
        let at = clock.elapsed
        if let l = currentLoaded, let f = l.feed, at <= l.offset + 0.5, f.received > 100_000 { feedFailures += 1 }
        unloadAll()
        if attempts <= 2 {
            setStatus(.loading)
            watchLoading()
            Task { [weak self, entry = queue.current?.id] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard let self, self.wantsPlay, self.queue.current?.id == entry, self.currentLoaded == nil else { return }
                self.load(from: at)
                self.play()
            }
            return
        }
        Task { [weak self, entry = queue.current?.id] in
            guard let self else { return }
            let online = await self.connection.check()
            guard self.wantsPlay, self.queue.current?.id == entry else { return }
            if online {
                // home answers, so it is this song: go on with the next
                self.attempts = 0
                if self.queue.next != nil { self.play(at: self.queue.index + 1) } else { self.setStatus(.paused) }
            } else if let i = self.queue.entries.indices.first(where: { $0 > self.queue.index && self.songs.localURL(self.queue.entries[$0].track.id) != nil }) {
                self.attempts = 0
                self.play(at: i)
            } else {
                self.resumeAt = at
                self.setStatus(.waiting)
            }
        }
    }

    /// Home answers again.
    func connectionIsBack() {
        guard status == .waiting else { return prefetch() }
        attempts = 0
        load(from: resumeAt)
        resumeAt = nil
        play()
    }

    private func tick() {
        guard jump == nil, let l = currentLoaded, l.seek == 0, l.item === av.currentItem else { return }
        let t = av.currentTime().seconds
        guard t.isFinite else { return }
        let now = l.offset + max(0, t)
        if abs(now - clock.elapsed) > 0.05 { clock.elapsed = now }
        l.feed?.heard(t)
        if clock.duration <= 0, let d = av.currentItem?.duration.seconds, d.isFinite, d > 0 { clock.duration = l.offset + d }
        if av.timeControlStatus == .playing {
            if awaitingSound, t > 0.05 {
                awaitingSound = false
                steps.data = l.feed?.began
                onSound?()
            }
            if t > 5 { attempts = 0 }
            reportProgress(force: false)
        }
        if case .at(let date) = sleep, Date() >= date { fallAsleep() }
    }

    private func statusChanged() {
        diary("player \(av.timeControlStatus.rawValue) \(av.reasonForWaitingToPlay?.rawValue ?? "") rate \(av.rate), was \(status), wants \(wantsPlay), items \(av.items().count)")
        guard status != .waiting || av.timeControlStatus == .playing else { return }
        switch av.timeControlStatus {
        case .playing:
            if awaitingSound, steps.playing == nil { steps.playing = Date() }
            setStatus(.playing)
        case .waitingToPlayAtSpecifiedRate:
            setStatus(.loading)
        default:
            if queue.current == nil {
                setStatus(.stopped)
            } else if !(wantsPlay && status == .loading) {
                setStatus(.paused)
            }
        }
    }

    private func setStatus(_ s: Status) {
        guard status != s else { return }
        status = s
        watchLoading()
        updateNowPlaying()
    }

    private func watchLoading() {
        patience?.cancel()
        patience = nil
        endBackground()
        guard wantsPlay && status != .playing else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "loading") { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }
        guard status != .waiting else { return }
        patience = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            // plenty of sound is here, but AVPlayer can't make anything of it: directly, then
            if let l = self.currentLoaded, let f = l.feed, l.item.status != .readyToPlay, f.received > 200_000 { return self.recover() }
            try? await Task.sleep(nanoseconds: 11_000_000_000)
            guard !Task.isCancelled, self.wantsPlay, self.status == .loading else { return }
            self.recover()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// The audio session was changed for the microphone, and AVFoundation may have paused because of that: go on, as soon as
    /// `mayPlay` (not over the phone's speaker while the car is still coming back).
    func keepGoing(when mayPlay: @escaping @MainActor () -> Bool) {
        revival?.cancel()
        revival = Task { [weak self] in
            for pause in [0.1, 0.3, 0.6, 1.0, 1.0] {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
                guard !Task.isCancelled, let self, self.wantsPlay else { return }
                if self.av.timeControlStatus == .paused, let l = self.currentLoaded, l.item.status == .readyToPlay, l.seek == 0, mayPlay() { self.av.play() }
            }
        }
    }

    /// AVFoundation paused by itself (a call, a removed headset).
    func pausedFromOutside() {
        diary("paused from outside")
        wantsPlay = false
        setStatus(queue.current == nil ? .stopped : .paused)
        reportProgress(force: true)
        onChange?()
    }

    // MARK: long items

    private func reportProgress(force: Bool) {
        guard long, let t = current, clock.elapsed > 1 else { return }
        guard force || Date().timeIntervalSince(lastProgress) >= 15 else { return }
        lastProgress = Date()
        onProgress?(t, clock.elapsed, clock.duration)
    }

    private func leaveLongItem() { reportProgress(force: true) }

    // MARK: after every change

    private func tellStarted() {
        guard let e = queue.current, e.id != startedID else { return }
        startedID = e.id
        onTrackStarted?(e.track)
        Task { await songs.touch(e.track) }
    }

    private func queueChanged(quietly: Bool = false) {
        if !quietly { tellStarted() }
        updateCommands()
        updateArtwork()
        updateFeedback()
        updateNowPlaying()
        fetchDetails()
        prefetchSoon()
        if quietly { return }
        onChange?()
        if !long && queue.current != nil && queue.upcoming.count < 3 { onQueueLow?() }
    }

    /// Fetches the next songs, but not in the first seconds of a new one: those come first.
    private func prefetchSoon() {
        prefetching?.cancel()
        prefetching = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { self?.prefetch() }
        }
    }

    /// Long mixes only over Wi-Fi: an hour is more than 100 MB.
    func prefetch() {
        guard queue.current != nil, !connection.isOffline else { return }
        let l = currentLoaded, isFed = l?.feed != nil && l?.offset == 0
        // one after the other: `arrived` calls again
        if isFed && !long && l?.arrived == false { return }
        let metered = connection.metered, kbps = metered ? settings.cellularQuality : 256
        var list = Array(queue.upcoming.prefix(max(1, settings.cacheAhead))).map(\.track)
        if !metered && !isFed, let c = current { list.append(c) }
        let wanted = list.filter { !metered || $0.duration < 1200 }.compactMap { t in
            subsonic.streamURL(t.id, kbps: kbps).map { SongStore.Wanted(track: t, url: $0) }
        }
        let keep = ([queue.current].compactMap { $0 } + queue.upcoming.prefix(10)).map(\.track.id)
        Task { await songs.fetch(wanted, keep: keep) }
    }

    /// Titles for songs the service sent as bare IDs (version 1 details only the first five).
    private func fetchDetails() {
        let from = max(0, queue.index)
        for e in queue.entries[min(from, queue.entries.count)...].prefix(6) where !e.track.known && !detailsAsked.contains(e.track.id) {
            let id = e.track.id
            detailsAsked.insert(id)
            Task {
                guard let t = try? await subsonic.song(id) else {
                    detailsAsked.remove(id)
                    return
                }
                queue.update(id) { old in
                    old.title = t.title
                    old.artist = t.artist
                    old.album = t.album
                    old.duration = t.duration
                    old.year = t.year
                    old.cover = t.cover
                    old.liked = t.liked
                }
                if current?.id == id {
                    if clock.duration <= 0 { clock.duration = t.duration }
                    updateArtwork()
                    updateNowPlaying()
                }
            }
        }
    }

    private func updateArtwork() {
        guard let t = current else {
            artworkID = nil
            artwork = nil
            return
        }
        let id = t.coverID
        guard artworkID != id else { return }
        artworkID = id
        if let ready = CoverStore.shared.ready(id, .full) {
            artwork = ready
            return
        }
        Task {
            let image = await CoverStore.shared.image(id, .full, from: subsonic)
            guard artworkID == id else { return }
            if image == nil { artworkID = nil }       // ask again with the next song or when home is back
            artwork = image
            updateNowPlaying()
        }
    }

    // MARK: lock screen, Control Center, the car's screen

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let going = status == .playing
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.known ? t.title : "Car DJ",
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.part ?? t.album,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: going ? speed : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: max(0, queue.index),
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.entries.count,
        ]
        if clock.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = clock.duration }
        if let image = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    func updateCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.skipForwardCommand.isEnabled = long
        c.skipBackwardCommand.isEnabled = long
        c.likeCommand.isEnabled = settings.lockScreenHeart && current != nil
        c.dislikeCommand.isEnabled = settings.lockScreenHeart && !long && current != nil
    }

    private func updateFeedback() {
        MPRemoteCommandCenter.shared().likeCommand.isActive = current?.liked ?? false
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                guard let self else { return .commandFailed }
                Task { @MainActor in action(self) }
                return .success
            }
        }
        on(c.playCommand) { $0.play() }
        on(c.pauseCommand) { $0.pause() }
        on(c.stopCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previousPressed() }
        on(c.skipForwardCommand) { $0.skip(by: 30) }
        on(c.skipBackwardCommand) { $0.skip(by: -15) }
        c.skipForwardCommand.preferredIntervals = [30]
        c.skipBackwardCommand.preferredIntervals = [15]
        c.likeCommand.localizedTitle = "Like"
        c.dislikeCommand.localizedTitle = "Never play this again"
        on(c.likeCommand) { p in
            if let t = p.current { p.onLike?(t, !t.liked) }
        }
        on(c.dislikeCommand) { p in
            if let t = p.current { p.onDislike?(t) }
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let to = e.positionTime
            Task { @MainActor in self.seek(to: to) }
            return .success
        }
        updateCommands()
    }

    /// Previous on the steering wheel. With "talk" switched on, two quick presses open the microphone; one press then
    /// waits a moment to see whether a second one follows.
    private func previousPressed() {
        guard settings.wheelTalk else { return previous() }
        if Date().timeIntervalSince(lastPrevious) < 1 {
            lastPrevious = .distantPast
            pendingPrevious?.cancel()
            onTalk?()
            return
        }
        lastPrevious = Date()
        pendingPrevious = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !Task.isCancelled { self?.previous() }
        }
    }
}
