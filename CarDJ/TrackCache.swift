import Foundation

/// Downloads the next few songs ahead of time, so the mix keeps playing through cellular dead zones.
/// Files live in Caches/tracks (the system may clear them; the newest 40 are kept).
actor TrackCache {
    private let dir: URL
    private var inFlight: Set<String> = []

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("tracks")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    nonisolated func localURL(_ id: String) -> URL? {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tracks").appendingPathComponent(Self.fileName(id))
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private static func fileName(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_") + ".aac"
    }

    func prefetch(_ items: [(id: String, url: URL)]) async {
        for item in items where localURL(item.id) == nil && !inFlight.contains(item.id) {
            inFlight.insert(item.id)
            defer { inFlight.remove(item.id) }
            do {
                let (tmp, response) = try await URLSession.shared.download(from: item.url)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { continue }
                let dest = dir.appendingPathComponent(Self.fileName(item.id))
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
            } catch {
                // offline or the server is busy: the song streams when its turn comes, or is retried next time
            }
        }
        prune()
    }

    private func prune(keep: Int = 40) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for f in sorted.dropFirst(keep) { try? fm.removeItem(at: f) }
    }
}
