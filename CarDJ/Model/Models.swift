import Foundation

// What the DJ service sends. Decoding is forgiving on purpose: a missing or odd field becomes a default, and one
// broken element never costs the whole list, so the app keeps working with an older or newer service.

/// One playable file.
struct Track: Identifiable, Equatable, Hashable, Codable {
    enum Kind: String, Codable { case song, mix, spoken, stream, recording }

    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var year: Int?
    var cover: String?
    var kind: Kind
    /// dB to add so that every song sounds equally loud.
    var gain: Double?
    /// The audible part of the file, in seconds.
    var start: Double?
    var end: Double?
    var liked: Bool
    /// Where the listener stopped last time (long items).
    var resume: Double?
    /// "Part 3 of 17"
    var part: String?

    init(id: String, title: String = "", artist: String = "", album: String = "", duration: Double = 0, year: Int? = nil,
         cover: String? = nil, kind: Kind = .song, gain: Double? = nil, start: Double? = nil, end: Double? = nil,
         liked: Bool = false, resume: Double? = nil, part: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.year = year
        self.cover = cover
        self.kind = kind
        self.gain = gain
        self.start = start
        self.end = end
        self.liked = liked
        self.resume = resume
        self.part = part
    }

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, duration, year, cover, kind, gain, start, end, liked, resume, part
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.text(.title)
        artist = c.text(.artist)
        album = c.text(.album)
        duration = c.number(.duration) ?? 0
        year = c.number(.year).map { Int($0) }
        cover = c.optionalText(.cover)
        kind = Kind(rawValue: c.text(.kind)) ?? .song
        gain = c.number(.gain)
        start = c.number(.start)
        end = c.number(.end)
        liked = c.flag(.liked)
        resume = c.number(.resume)
        part = c.optionalText(.part)
    }

    /// False for a placeholder whose details still have to be fetched.
    var known: Bool { !title.isEmpty }
    var coverID: String { cover ?? id }
    /// "Album · 1998"
    var albumLine: String {
        [album, year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Anything that can be played as a whole.
struct Item: Identifiable, Equatable, Hashable, Codable {
    /// An open list: the DJ may know kinds this app doesn't. Those are shown and played like all the others.
    struct Kind: RawRepresentable, Hashable, Codable {
        let rawValue: String

        init(rawValue: String) { self.rawValue = rawValue }
        init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }

        static let artist = Kind(rawValue: "artist"), album = Kind(rawValue: "album"), mix = Kind(rawValue: "mix")
        static let spoken = Kind(rawValue: "spoken"), station = Kind(rawValue: "station"), playlist = Kind(rawValue: "playlist")
        static let recording = Kind(rawValue: "recording"), genre = Kind(rawValue: "genre"), song = Kind(rawValue: "song")
        /// A song inside a mix, a series of mixes, who made them, who speaks.
        static let mixsong = Kind(rawValue: "mixsong"), series = Kind(rawValue: "series"), dj = Kind(rawValue: "dj")
        static let speaker = Kind(rawValue: "speaker")

        var plural: String {
            switch self {
            case .artist: return "Artists"
            case .album: return "Albums"
            case .mix: return "DJ Mixes"
            case .spoken: return "Spoken Word"
            case .station: return "Stations"
            case .playlist: return "Playlists"
            case .recording: return "Recordings"
            case .genre: return "Styles"
            case .song, .mixsong: return "Songs"
            case .series: return "Series"
            case .dj: return "DJs"
            case .speaker: return "Speakers"
            default: return rawValue.capitalized
            }
        }

        var symbol: String {
            switch self {
            case .artist: return "person.fill"
            case .album: return "square.stack.fill"
            case .mix, .mixsong: return "record.circle"
            case .spoken: return "book.fill"
            case .station: return "antenna.radiowaves.left.and.right"
            case .playlist: return "music.note.list"
            case .recording: return "waveform"
            case .genre: return "guitars.fill"
            case .series: return "square.stack.3d.up.fill"
            case .dj: return "headphones"
            case .speaker: return "person.wave.2.fill"
            default: return "music.note"
            }
        }

        /// What the things inside it are called.
        var parts: String {
            switch self {
            case .artist: return "Albums"
            case .series, .dj: return "Mixes"
            default: return "In here"
            }
        }
    }
    var kind: Kind
    var key: String
    var title: String
    var subtitle: String
    var cover: String?
    var count: Int?
    var duration: Double?
    var progress: Double?

    var id: String { kind.rawValue + ":" + key }

    init(kind: Kind, key: String, title: String, subtitle: String = "", cover: String? = nil, count: Int? = nil,
         duration: Double? = nil, progress: Double? = nil) {
        self.kind = kind
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
        self.count = count
        self.duration = duration
        self.progress = progress
    }

    enum CodingKeys: String, CodingKey { case kind, key, title, subtitle, cover, count, duration, progress }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        key = try c.decode(String.self, forKey: .key)
        title = c.text(.title)
        subtitle = c.text(.subtitle)
        cover = c.optionalText(.cover)
        count = c.number(.count).map { Int($0) }
        duration = c.number(.duration)
        progress = c.number(.progress)
    }

    /// A mix or a book: it is continued rather than shuffled.
    /// As much of the subtitle as fits under a cover: "Neon Harbour · 2019 · 5 songs" -> "Neon Harbour · 2019".
    var shortSubtitle: String {
        var parts = subtitle.components(separatedBy: " · ")
        while parts.count > 1 && parts.joined(separator: " · ").count > 20 { parts.removeLast() }
        return parts.joined(separator: " · ")
    }
    var isLong: Bool { kind == .spoken || kind == .mix }
}

/// Something for the player to do ("go back 30 seconds").
enum PlayerAction: Equatable {
    case next, previous, restart, pause, resume, shuffle
    case seekTo(Double)
    case seekBy(Double)
    /// Minutes; 0 = after this track, below 0 = timer off.
    case sleep(Int)
    case speed(Double)
    /// Louder or quieter by this much, or to a level between 0 and 1.
    case volume(by: Double)
    case volumeTo(Double)
}

extension PlayerAction: Decodable {
    enum CodingKeys: String, CodingKey { case type, seconds, minutes, rate, by, to }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch c.text(.type) {
        case "next": self = .next
        case "previous": self = .previous
        case "restart": self = .restart
        case "pause": self = .pause
        case "resume": self = .resume
        case "shuffle": self = .shuffle
        case "seek_to": self = .seekTo(c.number(.seconds) ?? 0)
        case "seek_by": self = .seekBy(c.number(.seconds) ?? 0)
        case "sleep": self = .sleep(Int(c.number(.minutes) ?? 0))
        case "speed": self = .speed(c.number(.rate) ?? 1)
        case "volume":
            if let to = c.number(.to) {
                self = .volumeTo(min(1, max(0, to)))
            } else if let by = c.number(.by) {
                self = .volume(by: by)
            } else {
                throw DecodingError.dataCorruptedError(forKey: .by, in: c, debugDescription: "volume without a number")
            }
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown action")
        }
    }
}

/// The DJ's answer to a request.
struct Answer: Equatable, Decodable {
    enum Replace: String { case now, afterCurrent = "after_current", append, nothing = "none" }

    var request: Int?
    var intent = ""
    var replace = Replace.nothing
    var ids: [String] = []
    var tracks: [Track] = []
    /// The song in `ids` to begin with; the ones before it are what was heard already.
    var startIndex = 0
    var startAt: Double?
    /// A newer request overtook this one: to be ignored.
    var stale = false
    var long = false
    var title = ""
    var kind: String?
    var cover: String?
    var summary = ""
    /// What the DJ says aloud; nil or empty = nothing.
    var say: String?
    var heard: String?
    var choices: [Item] = []
    var undo = false
    var action: PlayerAction?
    var seconds: Double?

    init() {}

    enum CodingKeys: String, CodingKey {
        case request, intent, replace, ids, tracks, stale, long, title, kind, cover, summary, say, heard, choices, undo, action, seconds
        case startAt = "start_at"
        case startIndex = "start_index"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        request = c.number(.request).map { Int($0) }
        intent = c.text(.intent)
        replace = Replace(rawValue: c.text(.replace)) ?? .nothing
        ids = (try? c.decodeIfPresent([String].self, forKey: .ids)) ?? []
        tracks = c.list(.tracks)
        startIndex = max(0, Int(c.number(.startIndex) ?? 0))
        startAt = c.number(.startAt)
        stale = c.flag(.stale)
        long = c.flag(.long)
        title = c.text(.title)
        kind = c.optionalText(.kind)
        cover = c.optionalText(.cover)
        summary = c.text(.summary)
        heard = c.optionalText(.heard)
        choices = c.list(.choices)
        undo = c.flag(.undo)
        action = try? c.decodeIfPresent(PlayerAction.self, forKey: .action)
        seconds = c.number(.seconds)
        // Version 1 of the service has no "say" (and no "request"): the summary was read out, except for "skip"
        say = c.contains(.request) || c.contains(.say) ? c.optionalText(.say) : (intent == "skip" ? nil : summary)
    }

    /// The songs in order, with the details the service sent.
    var queue: [Track] {
        let known = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.map { known[$0] ?? Track(id: $0) }
    }

    var startsMusic: Bool { replace == .now && !ids.isEmpty }

    /// A question was answered: spoken even when only new mixes are announced.
    var isReply: Bool { ["info", "now_playing", "none", "save"].contains(intent) }
}

/// A ready-made request: a big button.
struct Pick: Identifiable, Equatable, Codable, Hashable {
    var title: String
    var subtitle: String
    var symbol: String
    var text: String
    var id: String { title + "|" + text }

    init(title: String, subtitle: String = "", symbol: String = "music.note", text: String) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.text = text
    }

    enum CodingKeys: String, CodingKey { case title, subtitle, symbol, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        title = c.optionalText(.title) ?? text
        subtitle = c.text(.subtitle)
        symbol = c.optionalText(.symbol) ?? "music.note"
    }
}

/// A request from the listener's history.
struct Recent: Identifiable, Equatable, Codable {
    var text: String
    var title: String
    var ago: String
    var id: String { text + "|" + ago }
    /// What was meant ("Reggae"), or the words when the DJ didn't say.
    var name: String { title.isEmpty ? text.prefix(1).uppercased() + text.dropFirst() : title }

    enum CodingKeys: String, CodingKey { case text, title, ago }

    init(text: String, title: String = "", ago: String = "") {
        self.text = text
        self.title = title
        self.ago = ago
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        title = c.text(.title)
        ago = c.text(.ago)
    }
}

struct Shelf: Identifiable, Equatable, Codable {
    var id: String
    var title: String
    var items: [Item]
    var total: Int

    enum CodingKeys: String, CodingKey { case id, title, items, total }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.text(.title)
        items = c.list(.items)
        total = c.number(.total).map { Int($0) } ?? items.count
    }
}

struct Home: Equatable, Codable {
    var greeting = ""
    var unfinished: [Item] = []
    var picks: [Pick] = []
    var recent: [Recent] = []
    var shelves: [Shelf] = []

    init() {}

    enum CodingKeys: String, CodingKey {
        case greeting, picks, recent, shelves
        case unfinished = "continue"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        greeting = c.text(.greeting)
        unfinished = c.list(.unfinished)
        picks = c.list(.picks)
        recent = c.list(.recent)
        shelves = c.list(.shelves)
    }
}

/// The queue the service remembers for this phone: shown when the phone itself has none (a new installation).
struct SessionState: Equatable, Decodable {
    var title: String
    var summary: String
    var long: Bool
    var kind: String?
    var index: Int
    var startAt: Double?
    var queue: [Track]

    enum CodingKeys: String, CodingKey {
        case title, summary, long, kind, pos, queue
        case startIndex = "start_index"
        case startAt = "start_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.text(.title)
        summary = c.text(.summary)
        long = c.flag(.long)
        kind = c.optionalText(.kind)
        index = max(0, Int(c.number(.startIndex) ?? c.number(.pos) ?? 0))
        startAt = c.number(.startAt)
        queue = c.list(.queue)
    }
}

struct Page: Equatable, Decodable {
    var items: [Item]
    var total: Int

    enum CodingKeys: String, CodingKey { case items, total }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.list(.items)
        total = c.number(.total).map { Int($0) } ?? items.count
    }
}

struct ItemDetail: Equatable, Decodable {
    var item: Item
    var tracks: [Track]
    var albums: [Item]

    enum CodingKeys: String, CodingKey { case item, tracks, albums }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(Item.self, forKey: .item)
        tracks = c.list(.tracks)
        albums = c.list(.albums)
    }
}

struct SearchSection: Identifiable, Equatable, Decodable {
    var kind: String
    var title: String
    var items: [Item]
    var tracks: [Track]
    var id: String { kind }

    enum CodingKeys: String, CodingKey { case kind, title, items, tracks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        title = c.optionalText(.title) ?? kind.capitalized
        items = c.list(.items)
        tracks = c.list(.tracks)
    }
}

struct SearchResult: Decodable {
    var sections: [SearchSection]

    enum CodingKeys: String, CodingKey { case sections }

    init(from decoder: Decoder) throws {
        sections = try decoder.container(keyedBy: CodingKeys.self).list(.sections)
    }
}

struct Health: Decodable, Equatable {
    var ok: Bool
    var tracks: Int
    var version: String?
    var counts: [String: Int]

    /// "2.0" -> 2; version 1 didn't say.
    var major: Int { Int(version?.prefix { $0.isNumber } ?? "") ?? 1 }

    enum CodingKeys: String, CodingKey { case ok, tracks, version, counts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.flag(.ok)
        tracks = c.number(.tracks).map { Int($0) } ?? 0
        version = c.optionalText(.version) ?? c.number(.version).map { String(Int($0)) }
        counts = (try? c.decodeIfPresent([String: Int].self, forKey: .counts)) ?? [:]
    }
}

struct DJVoice: Decodable, Identifiable, Equatable {
    var id: String
    var name: String

    /// Shown before the list arrives from the PC, or when it can't be reached.
    static let defaults = [DJVoice(id: "af_heart", name: "Heart (American, warm)"),
                           DJVoice(id: "af_bella", name: "Bella (American, smooth)"),
                           DJVoice(id: "af_nicole", name: "Nicole (American, whispery)")]
}

struct VoiceList: Decodable {
    var voices: [DJVoice]

    enum CodingKeys: String, CodingKey { case voices }

    init(from decoder: Decoder) throws {
        voices = try decoder.container(keyedBy: CodingKeys.self).list(.voices)
    }
}

// MARK: forgiving decoding

struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension KeyedDecodingContainer {
    func text(_ key: Key) -> String { (try? decodeIfPresent(String.self, forKey: key)) ?? "" }

    func optionalText(_ key: Key) -> String? {
        let s = text(key)
        return s.isEmpty ? nil : s
    }

    func number(_ key: Key) -> Double? {
        guard let n = try? decodeIfPresent(Double.self, forKey: key), n.isFinite else { return nil }
        return n
    }

    func flag(_ key: Key) -> Bool { (try? decodeIfPresent(Bool.self, forKey: key)) ?? false }

    func list<Value: Decodable>(_ key: Key) -> [Value] {
        ((try? decodeIfPresent([Lossy<Value>].self, forKey: key)) ?? []).compactMap(\.value)
    }
}

// MARK: how times are written

enum Clock {
    /// 3:07, 1:02:45
    static func text(_ seconds: Double) -> String {
        let t = Int(seconds.isFinite ? max(0, seconds) : 0)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// "1 h 12 min", "47 min"
    static func length(_ seconds: Double) -> String {
        let m = Int((seconds.isFinite ? max(0, seconds) : 0) / 60 + 0.5)
        if m >= 60 { return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min" }
        return "\(max(1, m)) min"
    }
}
