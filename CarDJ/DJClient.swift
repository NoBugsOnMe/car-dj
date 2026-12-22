import Foundation

/// The DJ service on the PC (port 8095). Requests stream back NDJSON: an early "first" track while the
/// planner thinks, then the "result" with the whole mix.
struct DJClient {
    let settings: Settings

    struct Answer {
        var intent: String
        var ids: [String]
        var replace: String        // now | after_current | append | none
        var summary: String
        var heard: String?
        var tracks: [Track]
    }

    enum Event {
        case first(String, Track?)
        case result(Answer)
    }

    private func request(_ path: String, method: String = "POST") throws -> URLRequest {
        let base = settings.djURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty, let url = URL(string: base + path) else { throw AppError.notConfigured }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer \(settings.djToken)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 90
        return r
    }

    /// A text request, or recorded audio (m4a), streamed: `onEvent` gets the first track and the result.
    func command(text: String? = nil, audio: Data? = nil, nowPlaying: String?,
                 onEvent: @escaping @MainActor (Event) -> Void) async throws {
        var r = try request("/v1/command?stream=1")
        if let audio {
            let boundary = "cardj-\(UUID().uuidString)"
            r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func field(_ name: String, _ value: String) {
                body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
            }
            field("session", settings.sessionID)
            if let nowPlaying { field("now_playing", nowPlaying) }
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"request.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
            body.append(audio)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            r.httpBody = body
        } else {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var j: [String: Any] = ["text": text ?? "", "session": settings.sessionID]
            if let nowPlaying { j["now_playing"] = nowPlaying }
            r.httpBody = try JSONSerialization.data(withJSONObject: j)
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: r)
        try check(response)
        for try await line in bytes.lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            switch obj["event"] as? String {
            case "first":
                if let id = obj["id"] as? String {
                    await onEvent(.first(id, Self.tracks(obj["tracks"]).first))
                }
            case "result":
                await onEvent(.result(Self.answer(obj)))
            case "error":
                throw AppError.server(obj["summary"] as? String ?? "DJ error")
            default:
                break
            }
        }
    }

    func more() async throws -> Answer {
        var r = try request("/v1/more")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["session": settings.sessionID])
        let (data, response) = try await URLSession.shared.data(for: r)
        try check(response)
        return Self.answer(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
    }

    func played(_ id: String) {
        guard var r = try? request("/v1/played") else { return }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["session": settings.sessionID, "id": id])
        URLSession.shared.dataTask(with: r).resume()
    }

    func warm() {
        guard let r = try? request("/v1/warm") else { return }
        URLSession.shared.dataTask(with: r).resume()
    }

    /// The DJ's voice (Kokoro on the PC) saying `text`, as WAV.
    func say(_ text: String, voice: String) async throws -> Data {
        var r = try request("/v1/say")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice": voice])
        r.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: r)
        try check(response)
        return data
    }

    func voices() async throws -> [(id: String, name: String)] {
        let r = try request("/v1/voices", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: r)
        try check(response)
        let j = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (j?["voices"] as? [[String: String]] ?? []).compactMap { v in
            guard let id = v["id"], let name = v["name"] else { return nil }
            return (id: id, name: name)
        }
    }

    func health() async throws -> String {
        let r = try request("/v1/health", method: "GET")
        let (data, response) = try await URLSession.shared.data(for: r)
        try check(response)
        let j = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return "\(j?["tracks"] as? Int ?? 0) tracks"
    }

    private func check(_ response: URLResponse) throws {
        guard let h = response as? HTTPURLResponse else { return }
        if h.statusCode == 401 { throw AppError.server("The DJ token is wrong (Settings).") }
        if h.statusCode >= 400 { throw AppError.server("DJ service error \(h.statusCode)") }
    }

    private static func tracks(_ v: Any?) -> [Track] {
        (v as? [[String: Any]] ?? []).compactMap { t in
            guard let id = t["id"] as? String else { return nil }
            return Track(id: id, title: t["title"] as? String ?? "", artist: t["artist"] as? String ?? "",
                         album: t["album"] as? String ?? "", duration: t["duration"] as? Double ?? 0, coverArt: nil)
        }
    }

    private static func answer(_ o: [String: Any]) -> Answer {
        Answer(intent: o["intent"] as? String ?? "", ids: o["ids"] as? [String] ?? [],
               replace: o["replace"] as? String ?? "none", summary: o["summary"] as? String ?? "",
               heard: o["heard"] as? String, tracks: tracks(o["tracks"]))
    }
}
