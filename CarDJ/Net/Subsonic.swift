import CryptoKit
import Foundation

/// Navidrome through the Subsonic API: the audio itself, covers, hearts, and details of songs the DJ sent without any.
struct Subsonic {
    let settings: Settings

    func url(_ method: String, _ params: [URLQueryItem] = []) -> URL? {
        guard var c = URLComponents(string: Settings.address(settings.navidromeURL)), c.host != nil else { return nil }
        c.path += "/rest/" + method
        c.queryItems = auth() + params
        return c.url
    }

    private func auth() -> [URLQueryItem] {
        let salt = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        let token = Insecure.MD5.hash(data: Data((settings.password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        return [URLQueryItem(name: "u", value: settings.username), URLQueryItem(name: "t", value: token),
                URLQueryItem(name: "s", value: salt), URLQueryItem(name: "v", value: "1.16.1"),
                URLQueryItem(name: "c", value: "CarDJ"), URLQueryItem(name: "f", value: "json")]
    }

    /// AAC at `kbps`, starting `offset` seconds into the song (Navidrome cuts it there, so a two-hour mix can be
    /// resumed in the middle without downloading its beginning).
    func streamURL(_ id: String, kbps: Int = 256, offset: Double = 0) -> URL? {
        var p = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "format", value: "aac"),
                 URLQueryItem(name: "maxBitRate", value: String(kbps))]
        if offset >= 1 { p.append(URLQueryItem(name: "timeOffset", value: String(Int(offset)))) }
        return url("stream", p)
    }

    func coverURL(_ id: String, size: Int) -> URL? {
        url("getCoverArt", [URLQueryItem(name: "id", value: id), URLQueryItem(name: "size", value: String(size))])
    }

    func song(_ id: String) async throws -> Track {
        guard let s = try await call("getSong", [URLQueryItem(name: "id", value: id)])["song"] as? [String: Any] else {
            throw AppError.server("Navidrome doesn't have this song any more.")
        }
        return Track(id: id, title: s["title"] as? String ?? "", artist: s["artist"] as? String ?? "",
                     album: s["album"] as? String ?? "", duration: (s["duration"] as? NSNumber)?.doubleValue ?? 0,
                     year: (s["year"] as? NSNumber)?.intValue, cover: s["coverArt"] as? String, liked: s["starred"] != nil)
    }

    func star(_ id: String, _ on: Bool) async throws {
        _ = try await call(on ? "star" : "unstar", [URLQueryItem(name: "id", value: id)])
    }

    func ping() async throws { _ = try await call("ping", [], timeout: 6) }

    private func call(_ method: String, _ params: [URLQueryItem], timeout: Double = 15) async throws -> [String: Any] {
        guard let u = url(method, params) else { throw AppError.server("Navidrome's address in Settings isn't valid.") }
        var r = URLRequest(url: u)
        r.timeoutInterval = timeout
        let (data, _) = try await DJClient.network.data(for: r)
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let answer = root?["subsonic-response"] as? [String: Any] else {
            throw AppError.server("That address doesn't answer like Navidrome.")
        }
        guard answer["status"] as? String == "ok" else {
            let e = answer["error"] as? [String: Any]
            if let code = e?["code"] as? Int, code == 40 || code == 41 || code == 44 { throw AppError.wrongLogin }
            throw AppError.server("Navidrome: " + (e?["message"] as? String ?? "unknown problem"))
        }
        return answer
    }
}
