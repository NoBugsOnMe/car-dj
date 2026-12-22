import AVFoundation
import MediaPlayer
import UIKit

/// The play queue: AVQueuePlayer with the current song and the next one loaded, songs downloaded ahead
/// (TrackCache), now-playing info and remote commands for the car's screen and steering-wheel buttons.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var artwork: UIImage?

    var onTrackStarted: ((Track) -> Void)?
    var onQueueLow: (() -> Void)?

    private let av = AVQueuePlayer()
    private let settings: Settings
    private let cache = TrackCache()
    private var itemIDs: [ObjectIdentifier: String] = [:]
    private var currentObs: NSKeyValueObservation?
    private var rateObs: NSKeyValueObservation?
    private var timeObs: Any?
    private var artworkFor: String?
    private var detailsAsked: Set<String> = []
    private var subsonic: Subsonic { Subsonic(settings: settings) }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upcoming: [Track] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    var volume: Float {
        get { av.volume }
        set { av.volume = newValue }
    }

    init(settings: Settings) {
        self.settings = settings
        av.actionAtItemEnd = .advance
        currentObs = av.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.currentItemChanged() }
        }
        rateObs = av.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                self?.isPlaying = p.timeControlStatus != .paused
                self?.updateNowPlaying()
            }
        }
        timeObs = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 2), queue: .main) { [weak self] t in
            Task { @MainActor in self?.elapsed = t.seconds.isFinite ? t.seconds : 0 }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.next() }
        }
        setupRemoteCommands()
    }

    // MARK: queue changes

    /// A new mix: play `ids` from the first.
    func replaceAll(_ ids: [String], known: [Track] = []) {
        queue = ids.map { id in known.first { $0.id == id } ?? Track.placeholder(id) }
        index = queue.isEmpty ? -1 : 0
        rebuildAVQueue()
        if !queue.isEmpty { av.play() }
        afterChange()
    }

    /// Keep the current song, then `ids`.
    func replaceAfterCurrent(_ ids: [String], known: [Track] = []) {
        guard index >= 0 else { return replaceAll(ids, known: known) }
        queue = Array(queue[...index]) + ids.map { id in known.first { $0.id == id } ?? Track.placeholder(id) }
        rebuildAVQueue(keepCurrent: true)
        afterChange()
    }

    func append(_ ids: [String], known: [Track] = []) {
        let have = Set(queue.map(\.id))
        queue += ids.filter { !have.contains($0) }.map { id in known.first { $0.id == id } ?? Track.placeholder(id) }
        if index < 0 && !queue.isEmpty {
            index = 0
            rebuildAVQueue()
            av.play()
        } else {
            rebuildAVQueue(keepCurrent: true)
        }
        afterChange()
    }

    // MARK: transport

    func togglePlay() { isPlaying ? pause() : play() }
    func play() { if current != nil { av.play() } }
    func pause() { av.pause() }

    func next() {
        guard index + 1 < queue.count else { av.pause(); onQueueLow?(); return }
        index += 1
        rebuildAVQueue()
        av.play()
        afterChange()
    }

    func previous() {
        if elapsed > 5 || index <= 0 {
            av.seek(to: .zero)
            return
        }
        index -= 1
        rebuildAVQueue()
        av.play()
        afterChange()
    }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        let t = max(0, seconds)
        av.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
        elapsed = t
    }

    /// The song's length: from Navidrome, else from the stream once AVFoundation knows it.
    var duration: Double {
        if let d = current?.duration, d > 0 { return d }
        let s = av.currentItem?.duration.seconds ?? 0
        return s.isFinite ? s : 0
    }

    func play(at i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        rebuildAVQueue()
        av.play()
        afterChange()
    }

    // MARK: AVQueuePlayer

    private func makeItem(_ id: String) -> AVPlayerItem? {
        let asset: AVURLAsset
        if let local = cache.localURL(id) {
            asset = AVURLAsset(url: local)
        } else if let remote = subsonic.streamURL(id) {
            // Navidrome streams ADTS AAC without a file extension: tell AVFoundation the type
            asset = AVURLAsset(url: remote, options: ["AVURLAssetOutOfBandMIMETypeKey": "audio/aac"])
        } else {
            return nil
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        itemIDs[ObjectIdentifier(item)] = id
        // the visualizer's audio tap on the item's track (attached as soon as the track is known)
        Task { [weak item] in
            if let track = try? await asset.loadTracks(withMediaType: .audio).first,
               let mix = AudioTap.shared.audioMix(for: track) {
                item?.audioMix = mix
            }
        }
        return item
    }

    /// AVQueuePlayer holds the current song and the next one.
    private func rebuildAVQueue(keepCurrent: Bool = false) {
        let items = av.items()
        if keepCurrent, let cur = av.currentItem, itemIDs[ObjectIdentifier(cur)] == current?.id {
            for it in items where it !== cur { av.remove(it) }
        } else {
            av.removeAllItems()
            itemIDs.removeAll()
            if let c = current, let it = makeItem(c.id) { av.insert(it, after: nil) }
        }
        if index + 1 < queue.count, let it = makeItem(queue[index + 1].id) {
            av.insert(it, after: av.items().last)
        }
        let live = Set(av.items().map { ObjectIdentifier($0) })
        itemIDs = itemIDs.filter { live.contains($0.key) }
    }

    private func currentItemChanged() {
        guard let item = av.currentItem, let id = itemIDs[ObjectIdentifier(item)] else { return }
        if current?.id != id, let i = queue.firstIndex(where: { $0.id == id }), i > index {
            index = i      // AVQueuePlayer moved on by itself
            if index + 1 < queue.count, av.items().count < 2, let it = makeItem(queue[index + 1].id) {
                av.insert(it, after: av.items().last)
            }
            afterChange()
        }
    }

    private var lastStarted: String?

    private func afterChange() {
        guard let cur = current else { updateNowPlaying(); return }
        if lastStarted != cur.id {
            lastStarted = cur.id
            onTrackStarted?(cur)
        }
        loadDetails()
        prefetch()
        updateNowPlaying()
        if upcoming.count < 3 { onQueueLow?() }
    }

    private func prefetch() {
        let ahead = queue.dropFirst(index + 1).prefix(max(1, settings.cacheAhead))
        let items = ahead.compactMap { t in subsonic.streamURL(t.id).map { (id: t.id, url: $0) } }
        Task.detached(priority: .utility) { [cache] in await cache.prefetch(items) }
    }

    /// Titles and cover art for the current song and the next few (the DJ sends only the first five).
    private func loadDetails() {
        let range = max(0, index)..<min(queue.count, index + 6)
        for i in range where !detailsAsked.contains(queue[i].id) {
            let id = queue[i].id
            detailsAsked.insert(id)
            Task {
                guard let t = try? await subsonic.song(id) else { detailsAsked.remove(id); return }
                if let j = queue.firstIndex(where: { $0.id == id }) { queue[j] = t }
                if current?.id == id { updateNowPlaying() }
            }
        }
    }

    // MARK: now playing + remote commands

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else { center.nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title.isEmpty ? "Car DJ" : t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: av.currentTime().seconds.isFinite ? av.currentTime().seconds : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if t.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = t.duration }
        if let img = artwork, artworkFor == t.id {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        } else if let cover = t.coverArt, artworkFor != t.id {
            artworkFor = t.id
            artwork = nil
            if let u = subsonic.coverURL(cover) {
                Task {
                    if let (data, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: data),
                       artworkFor == t.id {
                        artwork = img
                        updateNowPlaying()
                    }
                }
            }
        }
        center.nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.togglePlay() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
    }
}
