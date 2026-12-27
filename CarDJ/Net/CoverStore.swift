import ImageIO
import UIKit

/// Cover pictures: from memory, then from disk, then from Navidrome, scaled to the size they are shown at.
actor CoverStore {
    static let shared = CoverStore()

    /// Pixels Navidrome is asked for.
    enum Size: Int { case row = 180, card = 480, full = 1000 }

    /// NSCache may be used from any thread.
    private final class Memory: @unchecked Sendable { let cache = NSCache<NSString, UIImage>() }

    private nonisolated let memory = Memory()
    private let dir: URL
    private var loading: [String: Task<UIImage?, Never>] = [:]
    private var written = 0

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        memory.cache.totalCostLimit = 90 << 20
    }

    private static func key(_ id: String, _ size: Size) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + "@\(size.rawValue)"
    }

    /// Straight from memory, for the first frame of a row.
    nonisolated func ready(_ id: String, _ size: Size) -> UIImage? {
        memory.cache.object(forKey: Self.key(id, size) as NSString)
    }

    func image(_ id: String, _ size: Size, from server: Subsonic) async -> UIImage? {
        let key = Self.key(id, size)
        if let i = memory.cache.object(forKey: key as NSString) { return i }
        if let t = loading[key] { return await t.value }
        let file = dir.appendingPathComponent(key)
        let url = server.coverURL(id, size: size.rawValue)
        let task = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: file), let i = Self.decode(data, size) { return i }
            guard let url, let (data, response) = try? await DJClient.network.data(from: url),
                  (response as? HTTPURLResponse)?.mimeType?.hasPrefix("image") == true, let i = Self.decode(data, size) else { return nil }
            try? data.write(to: file, options: .atomic)
            return i
        }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image {
            memory.cache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale) * 4)
            written += 1
            if written % 200 == 0 { prune() }
        }
        return image
    }

    private static func decode(_ data: Data, _ size: Size) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: size.rawValue]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func prune(keep: Int = 3000) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]), files.count > keep else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (f, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(keep) { try? fm.removeItem(at: f) }
    }

    func removeAll() {
        memory.cache.removeAllObjects()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
