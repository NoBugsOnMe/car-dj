import Foundation

/// The DJ service on the PC (port 8095). The calls and their fields are described in the service's API.md.
struct DJClient {
    let settings: Settings

    enum Event {
        /// The words the DJ understood, before it has an answer.
        case heard(String)
        /// A first song to play at once while the rest is being worked out.
        case first(Track, title: String?)
        case result(Answer)
        /// To something sent at a pause: nothing was done yet, more may be coming. `pause`: the silence that ends it.
        case wait(pause: Double?)
    }

    struct Context {
        var nowPlaying: String?
        var position: Double?
        var source = "mic"
    }

    /// Tells the service what this app understands (`start_index`); without it, it answers as for version 1.
    static let client = "cardj/2.0"

    static let network: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    // MARK: requests in words

    /// Sends words, or a recording (in one or more parts), and reports what comes back line by line.
    /// `ahead`: this is what was said until a pause. What is sent later with the same `ticket` replaces it.
    func command(text: String? = nil, audio: [Data] = [], ticket: String? = nil, ahead: Bool = false, context: Context,
                 onEvent: @escaping @MainActor (Event) -> Void) async throws {
        var r = try request("/v1/command", query: [URLQueryItem(name: "stream", value: "1")], method: "POST")
        r.timeoutInterval = 75          // a hard request can take the DJ a while, the first song comes much sooner
        var fields: [String: Any] = ["session": settings.sessionID, "source": context.source]
        if let id = context.nowPlaying { fields["now_playing"] = id }
        if let p = context.position { fields["position"] = (p * 10).rounded() / 10 }
        if let ticket { fields["ticket"] = ticket }
        if ahead { fields["ahead"] = 1 }
        if !audio.isEmpty {
            let form = Self.multipart(fields: fields.mapValues { "\($0)" }, audio: audio)
            r.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
            r.httpBody = form.body
        } else {
            fields["text"] = text ?? ""
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        let (bytes, response) = try await Self.network.bytes(for: r)
        try Self.check(response)
        for try await line in bytes.lines {
            guard let event = try Self.event(line) else { continue }
            await onEvent(event)
        }
    }

    static func multipart(fields: [String: String], audio: [Data]) -> (boundary: String, body: Data) {
        let boundary = "cardj-" + UUID().uuidString
        var body = Data()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        for (i, part) in audio.enumerated() {
            body.append(Data(("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"request-\(i + 1).m4a\"\r\n"
                              + "Content-Type: audio/mp4\r\n\r\n").utf8))
            body.append(part)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return (boundary, body)
    }

    private struct Line: Decodable {
        var event: String
        var text: String
        var id: String?
        var title: String?
        var summary: String
        var tracks: [Track]
        var pause: Double?

        enum CodingKeys: String, CodingKey { case event, text, id, title, summary, tracks, pause }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            event = c.text(.event)
            text = c.text(.text)
            id = c.optionalText(.id)
            title = c.optionalText(.title)
            summary = c.text(.summary)
            tracks = c.list(.tracks)
            pause = c.number(.pause)
        }
    }

    /// One line of the answer; nil for lines this version doesn't know.
    static func event(_ line: String) throws -> Event? {
        let data = Data(line.utf8)
        guard let l = try? JSONDecoder().decode(Line.self, from: data) else { return nil }
        switch l.event {
        case "heard":
            return .heard(l.text)
        case "first":
            guard let id = l.id ?? l.tracks.first?.id else { return nil }
            return .first(l.tracks.first ?? Track(id: id), title: l.title)
        case "result":
            return .result(try JSONDecoder().decode(Answer.self, from: data))
        case "wait":
            return .wait(pause: l.pause)
        case "error":
            throw AppError.server(l.summary.isEmpty ? "The DJ ran into a problem." : l.summary)
        default:
            return nil
        }
    }

    // MARK: everything else

    func play(_ item: Item, track: String? = nil, shuffle: Bool = false, restart: Bool = false) async throws -> Answer {
        var body: [String: Any] = ["kind": item.kind.rawValue, "key": item.key]
        if let track { body["track"] = track }
        if shuffle { body["shuffle"] = true }
        if restart { body["restart"] = true }
        return try await post("/v1/play", body)
    }

    /// One song, then music like it.
    func playSong(_ id: String) async throws -> Answer { try await post("/v1/play", ["kind": "song", "key": id]) }

    func correct(request: Int, to item: Item) async throws -> Answer {
        try await post("/v1/correct", ["request": request, "kind": item.kind.rawValue, "key": item.key])
    }

    func undo() async throws -> Answer { try await post("/v1/undo", [:]) }
    /// Called off: whatever was sent with this ticket counts as never said.
    func forget(_ ticket: String) { notify("/v1/forget", ["ticket": ticket]) }
    func more() async throws -> Answer { try await post("/v1/more", [:], timeout: 40) }
    func dislike(_ id: String) async throws -> Answer { try await post("/v1/dislike", ["id": id]) }

    func like(_ id: String, _ liked: Bool) async throws {
        let _: Done = try await post("/v1/like", ["id": id, "liked": liked])
    }

    func played(_ id: String) { notify("/v1/played", ["id": id]) }

    func progress(_ id: String, position: Double, duration: Double) {
        notify("/v1/progress", ["id": id, "position": position.rounded(), "duration": duration.rounded()])
    }

    func queue(_ ids: [String], index: Int) { notify("/v1/queue", ["ids": ids, "index": index]) }
    func warm() { notify("/v1/warm", [:]) }
    func metrics(_ values: [String: Any]) { notify("/v1/metrics", values) }

    func home() async throws -> Home {
        try await get("/v1/home", [URLQueryItem(name: "session", value: settings.sessionID)])
    }

    func browse(_ kind: Item.Kind, query: String = "", sort: String = "name", offset: Int = 0, limit: Int = 60) async throws -> Page {
        try await get("/v1/browse", [URLQueryItem(name: "kind", value: kind.rawValue), URLQueryItem(name: "q", value: query),
                                     URLQueryItem(name: "sort", value: sort), URLQueryItem(name: "offset", value: String(offset)),
                                     URLQueryItem(name: "limit", value: String(limit))])
    }

    func search(_ query: String) async throws -> [SearchSection] {
        let r: SearchResult = try await get("/v1/search", [URLQueryItem(name: "q", value: query)])
        return r.sections
    }

    func detail(_ item: Item) async throws -> ItemDetail {
        try await get("/v1/item", [URLQueryItem(name: "kind", value: item.kind.rawValue), URLQueryItem(name: "key", value: item.key)])
    }

    /// The queue the DJ last made for this phone.
    func lastQueue() async throws -> SessionState { try await get("/v1/session/" + settings.sessionID, []) }

    func health(timeout: Double = 5) async throws -> Health { try await get("/v1/health", [], timeout: timeout) }

    func voices() async throws -> [DJVoice] {
        let list: VoiceList = try await get("/v1/voices", [])
        return list.voices
    }

    /// The DJ's voice (Kokoro on the PC) saying `text`, as WAV.
    func say(_ text: String, voice: String) async throws -> Data {
        var r = try request("/v1/say", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice": voice])
        let (data, response) = try await Self.network.data(for: r)
        try Self.check(response)
        return data
    }

    // MARK: plumbing

    private struct Done: Decodable {}

    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") throws -> URLRequest {
        let base = Settings.address(settings.djURL)
        guard !base.isEmpty else { throw AppError.notConfigured }
        guard var c = URLComponents(string: base + path) else { throw AppError.server("The DJ's address in Settings isn't valid.") }
        if !query.isEmpty { c.queryItems = query }
        guard let url = c.url, url.host != nil else { throw AppError.server("The DJ's address in Settings isn't valid.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer " + settings.djToken, forHTTPHeaderField: "Authorization")
        r.setValue(Self.client, forHTTPHeaderField: "X-Client")
        return r
    }

    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem], timeout: Double = 15) async throws -> T {
        var r = try request(path, query: query)
        r.timeoutInterval = timeout
        let (data, response) = try await Self.network.data(for: r)
        try Self.check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], timeout: Double = 20) async throws -> T {
        var r = try posting(path, body)
        r.timeoutInterval = timeout
        let (data, response) = try await Self.network.data(for: r)
        try Self.check(response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func posting(_ path: String, _ body: [String: Any]) throws -> URLRequest {
        var r = try request(path, method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body.merging(["session": settings.sessionID]) { a, _ in a })
        return r
    }

    /// Tells the service something and doesn't wait; nothing is lost when it isn't there.
    private func notify(_ path: String, _ body: [String: Any]) {
        guard let r = try? posting(path, body) else { return }
        Self.network.dataTask(with: r).resume()
    }

    private static func check(_ response: URLResponse) throws {
        guard let h = response as? HTTPURLResponse else { return }
        switch h.statusCode {
        case ..<400: return
        case 401, 403: throw AppError.wrongToken
        case 404, 405: throw AppError.unsupported
        default: throw AppError.server("The DJ ran into a problem (error \(h.statusCode)).")
        }
    }
}
