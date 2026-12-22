import CryptoKit
import Foundation

/// Navidrome through the Subsonic API: stream URLs (256 kbps AAC), song details and cover art.
struct Subsonic {
    let settings: Settings

    private func auth() -> [URLQueryItem] {
        let salt = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        let token = Insecure.MD5.hash(data: Data((settings.password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        return [URLQueryItem(name: "u", value: settings.username), URLQueryItem(name: "t", value: token),
                URLQueryItem(name: "s", value: salt), URLQueryItem(name: "v", value: "1.16.1"),
                URLQueryItem(name: "c", value: "CarDJ"), URLQueryItem(name: "f", value: "json")]
    }

    func url(_ method: String, _ params: [URLQueryItem] = []) -> URL? {
        guard var c = URLComponents(string: settings.navidromeURL.trimmingCharacters(in: .whitespaces)) else { return nil }
        c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + "/rest/" + method
        c.queryItems = auth() + params
        return c.url
    }

    func streamURL(_ id: String) -> URL? {
        url("stream", [URLQueryItem(name: "id", value: id), URLQueryItem(name: "format", value: "aac"),
                       URLQueryItem(name: "maxBitRate", value: "256")])
    }

    func coverURL(_ id: String, size: Int = 600) -> URL? {
        url("getCoverArt", [URLQueryItem(name: "id", value: id), URLQueryItem(name: "size", value: String(size))])
    }

    func song(_ id: String) async throws -> Track {
        guard let u = url("getSong", [URLQueryItem(name: "id", value: id)]) else { throw AppError.notConfigured }
        let (data, _) = try await URLSession.shared.data(from: u)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resp = root["subsonic-response"] as? [String: Any],
              let s = resp["song"] as? [String: Any] else { throw AppError.server("Navidrome: no such song") }
        return Track(id: id, title: s["title"] as? String ?? "", artist: s["artist"] as? String ?? "",
                     album: s["album"] as? String ?? "", duration: s["duration"] as? Double ?? 0,
                     coverArt: s["coverArt"] as? String)
    }

    func ping() async throws {
        guard let u = url("ping") else { throw AppError.notConfigured }
        let (data, _) = try await URLSession.shared.data(from: u)
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let resp = root?["subsonic-response"] as? [String: Any]
        if resp?["status"] as? String != "ok" {
            let msg = (resp?["error"] as? [String: Any])?["message"] as? String ?? "login failed"
            throw AppError.server("Navidrome: \(msg)")
        }
    }
}

struct Track: Identifiable, Equatable {
    let id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var coverArt: String?
    var known: Bool { !title.isEmpty }

    static func placeholder(_ id: String) -> Track {
        Track(id: id, title: "", artist: "", album: "", duration: 0, coverArt: nil)
    }
}

enum AppError: LocalizedError {
    case notConfigured
    case server(String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Set up the server addresses and login in Settings first."
        case .server(let m): return m
        }
    }
}
