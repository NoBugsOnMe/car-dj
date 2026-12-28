import Foundation

/// Songs kept on the phone. The next ones in the queue are fetched ahead of time, so the music goes on through dead
/// zones, and everything fetched stays until the limit is reached (least recently played goes first). Together
/// they are the music that still plays when home can't be reached.
actor SongStore {
    struct Entry: Codable {
        var track: Track
        var bytes: Int64
        var used: Date
    }

    struct Wanted {
        var track: Track
        var url: URL
    }

    struct Usage: Equatable {
        var songs = 0
        var bytes: Int64 = 0
    }

    nonisolated let dir: URL
    private var index: [String: Entry] = [:]
    private var wanted: [Wanted] = []
    private var worker: Task<Void, Never>?
    private var loading: String?
    private var limit: Int64
    /// Songs of the queue that must not be removed to make room.
    private var needed: Set<String> = []
    private var onSaved: (@Sendable (String) -> Void)?

    init(folder: URL? = nil, limit: Int64 = 2 << 30) {
        // the folder version 1 used, so its songs are still there
        dir = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("tracks")
        self.limit = limit
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        index = Self.read(dir)
    }

    private static func read(_ dir: URL) -> [String: Entry] {
        let saved = (try? Data(contentsOf: dir.appendingPathComponent("index.json")))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        var out: [String: Entry] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        for f in files where f.pathExtension == "aac" {
            let name = f.deletingPathExtension().lastPathComponent
            let v = try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            out[name] = Entry(track: saved[name]?.track ?? Track(id: name), bytes: Int64(v?.fileSize ?? 0),
                              used: saved[name]?.used ?? v?.contentModificationDate ?? .distantPast)
        }
        return out
    }

    private static func name(_ id: String) -> String { id.replacingOccurrences(of: "/", with: "_") }

    private nonisolated func file(_ id: String) -> URL { dir.appendingPathComponent(Self.name(id) + ".aac") }

    nonisolated func localURL(_ id: String) -> URL? {
        let u = file(id)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    // MARK: fetching

    func tellWhenSaved(_ tell: @escaping @Sendable (String) -> Void) { onSaved = tell }

    /// Fetch these, in this order; anything else that was waiting is dropped.
    func fetch(_ list: [Wanted], keep: [String]) {
        needed = Set(keep.map(Self.name))
        wanted = list
        if let l = loading, !list.contains(where: { $0.track.id == l }) {
            worker?.cancel()
            worker = nil
            loading = nil
        }
        if worker == nil && !wanted.isEmpty { start() }
    }

    private func start() {
        worker = Task { [weak self] in
            while !Task.isCancelled, let next = await self?.next() {
                await self?.load(next)
            }
            if !Task.isCancelled { await self?.idle() }
        }
    }

    private func idle() { worker = nil }

    private func next() -> Wanted? {
        while !wanted.isEmpty {
            let w = wanted.removeFirst()
            if localURL(w.track.id) == nil {
                loading = w.track.id
                return w
            }
            touch(w.track)
        }
        loading = nil
        return nil
    }

    private func load(_ w: Wanted) async {
        defer { if loading == w.track.id { loading = nil } }
        // offline or the server is busy: the song streams when its turn comes, or is fetched another time
        guard let (tmp, response) = try? await URLSession.shared.download(from: w.url) else { return }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int64) ?? 0
        // Navidrome reports its errors with status 200 and a page of text
        guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode ?? 200 < 300,
              response.mimeType?.hasPrefix("audio") == true, size > 8_000 else { return }
        let to = file(w.track.id)
        try? FileManager.default.removeItem(at: to)
        guard (try? FileManager.default.moveItem(at: tmp, to: to)) != nil else { return }
        index[Self.name(w.track.id)] = Entry(track: w.track, bytes: size, used: Date())
        prune()
        save()
        onSaved?(w.track.id)
    }

    /// A song that has just been streamed from beginning to end.
    func adopt(_ arrived: URL, as track: Track) {
        let to = file(track.id), size = (try? FileManager.default.attributesOfItem(atPath: arrived.path)[.size] as? Int64) ?? 0
        guard localURL(track.id) == nil, size > 8_000, (try? FileManager.default.moveItem(at: arrived, to: to)) != nil else {
            try? FileManager.default.removeItem(at: arrived)
            return
        }
        index[Self.name(track.id)] = Entry(track: track, bytes: size, used: Date())
        prune()
        save()
        onSaved?(track.id)
    }

    // MARK: what is there

    /// A song was played: it moves to the back of the line for removal.
    func touch(_ track: Track) {
        let name = Self.name(track.id)
        guard var e = index[name] else { return }
        if track.known { e.track = track }
        e.used = Date()
        index[name] = e
        save()
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: file(id))
        index[Self.name(id)] = nil
        save()
    }

    func setLimit(_ bytes: Int64) {
        limit = bytes
        prune()
        save()
    }

    /// Songs that can be played without a connection, last played first. Books and whole mixes come last.
    func saved() -> [Track] {
        index.values.filter { $0.track.known }
            .sorted { ($0.track.kind == .song ? 1 : 0, $0.used) > ($1.track.kind == .song ? 1 : 0, $1.used) }
            .map(\.track)
    }

    var usage: Usage { Usage(songs: index.count, bytes: index.values.reduce(0) { $0 + $1.bytes }) }

    func removeAll() {
        for (name, _) in index where !needed.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name + ".aac"))
            index[name] = nil
        }
        save()
    }

    private func prune() {
        var total = index.values.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return }
        for (name, e) in index.sorted(by: { $0.value.used < $1.value.used }) where !needed.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name + ".aac"))
            index[name] = nil
            total -= e.bytes
            if total <= limit { return }
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
    }
}
