import CarPlay
import SwiftUI

// The lists on the car's screen, first as plain values: what the DJ sent, line by line. Those can be compared (only changes go to
// the car) and tested without a car. CarPlay's own items are made from them at the end.

/// One line of a list.
struct CarRow: Equatable {
    /// What a touch does.
    enum Action: Equatable {
        case talk
        /// Go on with what was on.
        case resume
        /// Words for the DJ, as if they had been said.
        case ask(String)
        case play(Item)
        /// Opens the list of all albums, all mixes, …
        case browse(Item.Kind)
        /// Opens a part of it: "B", and what begins with that.
        case open(String, [Item])
        /// To a song further down the queue.
        case jump(UUID)
        case playSaved
        case checkConnection
    }

    var title: String
    var detail = ""
    /// On a coloured tile: until the cover has arrived, or when there is none.
    var symbol: String
    var colour: CarColour
    var cover: String?
    /// 0...1, how far a mix or a book was heard.
    var progress: Double?
    var action: Action

    /// Leads to another list.
    var opens: Bool {
        switch action {
        case .browse, .open: return true
        default: return false
        }
    }

    /// CarPlay's item for this line. `chosen` gets the action and something to call when it is done; until then the car shows
    /// that it is working on it.
    @MainActor
    func item(picture: UIImage?, chosen: @escaping @MainActor (Action, @escaping () -> Void) -> Void) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail.isEmpty ? nil : detail, image: picture, accessoryImage: nil,
                              accessoryType: opens ? .disclosureIndicator : .none)
        if let p = progress, p > 0 { item.playbackProgress = CGFloat(min(1, p)) }
        let action = self.action
        item.handler = { _, done in
            Task { @MainActor in chosen(action, done) }
        }
        return item
    }
}

struct CarSection: Equatable {
    var title: String?
    /// For the strip of letters at the side of a long list.
    var letter: String?
    var rows: [CarRow]
}

/// The colour of a tile.
enum CarColour: Hashable {
    case brand, grey
    /// 0...1, around the colour wheel.
    case hue(Double)

    /// Always the same for the same thing, and nearly the same as on the phone: in 24 steps, so that hundreds of lines need few
    /// pictures.
    static func of(_ seed: String) -> CarColour { .hue(Double(CoverView.Placeholder.hash(seed) % 360 / 15) / 24) }
}

enum CarLists {
    /// What the start page is made of.
    struct Start {
        var home = Home()
        var picks: [Pick] = []
        /// The listener's own buttons.
        var presets: [Pick] = []
        var recent: [Recent] = []
        /// The song to go on with, when the music is paused.
        var paused: Track?
        var problem: AppError?
        /// How many songs play without a connection.
        var saved = 0
    }

    /// Short sections: some cars show only the first twelve lines while driving.
    static func forYou(_ s: Start) -> [CarSection] {
        var out: [CarSection] = []
        func add(_ title: String?, _ rows: [CarRow]) { if !rows.isEmpty { out.append(CarSection(title: title, rows: rows)) } }

        // always in the same place, whatever happens to the connection: nobody should have to look for it on the road
        var first = [CarRow(title: "Talk", detail: "Say what you want to hear", symbol: "mic.fill", colour: .brand, action: .talk)]
        if let t = s.paused { first.append(song(t, title: "Resume", detail: [t.title, t.artist], symbol: "play.fill", action: .resume)) }
        add(nil, first)
        if let p = s.problem {
            var rows = [CarRow(title: "Check again", symbol: "arrow.clockwise", colour: .grey, action: .checkConnection)]
            if s.saved > 0 {
                rows.insert(CarRow(title: "Play saved songs", detail: "\(s.saved.formatted()) on this phone", symbol: "iphone", colour: .grey, action: .playSaved), at: 0)
            }
            add(p == .noNetwork ? "Phone is offline" : "Can't reach home", rows)
        }
        add("My buttons", buttons(s.presets))
        add("Continue listening", s.home.unfinished.prefix(4).map(line))
        add("Quick picks", buttons(s.picks))
        add("Ask again", s.recent.prefix(6).map {
            CarRow(title: $0.name, detail: $0.ago, symbol: "arrow.clockwise", colour: .grey, action: .ask($0.text))
        })
        return out
    }

    /// What can be browsed in the car. Not the artists: there are thousands, and asking for one is quicker.
    static let kinds: [Item.Kind] = [.album, .mix, .spoken, .station, .playlist]

    static func library(_ home: Home) -> [CarSection] {
        let rows = kinds.enumerated().compactMap { i, kind -> CarRow? in
            let total = home.shelves.first { $0.id == kind.rawValue }?.total ?? 0
            // before the DJ has answered for the first time nothing is known: all of them, without numbers
            guard total > 0 || home.shelves.isEmpty else { return nil }
            return CarRow(title: kind.plural, detail: total > 0 ? total.formatted() : "", symbol: kind.symbol, colour: buttonColour(i), action: .browse(kind))
        }
        return rows.isEmpty ? [] : [CarSection(rows: rows)]
    }

    /// All of one kind, in the DJ's order. A long list is divided by first letters, and what is new stands on top. A list in the car
    /// ends after `limit` lines: when there are more, it only has the letters, and each opens a list of its own.
    static func all(_ items: [Item], new: [Item] = [], limit: Int = 500) -> [CarSection] {
        guard items.count > 24 else { return items.isEmpty ? [] : [CarSection(rows: items.map(line))] }
        let groups = Dictionary(grouping: items) { letter(of: $0.title) }
        let letters = groups.keys.sorted { ($0 == "#" ? "~" : $0) < ($1 == "#" ? "~" : $1) }
        let top = new.isEmpty ? [] : [CarSection(title: "Recently added", rows: new.map(line))]
        guard items.count + new.count > limit else {
            return top + letters.map { CarSection(title: $0, letter: $0, rows: (groups[$0] ?? []).map(line)) }
        }
        return top + [CarSection(title: "A to Z", rows: letters.map { l in
            let part = groups[l] ?? []
            return CarRow(title: l, detail: part.count.formatted(), symbol: l == "#" ? "number" : "\(l.lowercased()).circle.fill", colour: .of(l), action: .open(l, part))
        })]
    }

    /// A to Z, or "#". As the DJ sorts: signs and "The" in front don't count, and names that begin with a number come last.
    static func letter(of title: String) -> String {
        var plain = title.prefix(40).lowercased()
        if !plain.utf8.allSatisfy({ $0 < 128 }) {
            plain = plain.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? plain         // "ænima" -> "aenima"
        }
        var s = Substring(plain).drop { !$0.isLetter && !$0.isNumber }
        if let article = ["the ", "an ", "a "].first(where: { s.hasPrefix($0) }) {
            let rest = s.dropFirst(article.count).drop { !$0.isLetter && !$0.isNumber }
            if !rest.isEmpty { s = rest }
        }
        let first = s.prefix(1).uppercased()
        return first.count == 1 && first >= "A" && first <= "Z" ? first : "#"
    }

    static func upNext(_ queue: PlayQueue) -> [CarSection] {
        let next = queue.upcoming
        guard !next.isEmpty else { return [] }
        let rows = next.map { e in song(e.track, title: e.track.known ? e.track.title : "…", detail: [e.track.artist, e.track.part ?? ""], symbol: e.track.kind.symbol, action: .jump(e.id)) }
        let what = next.contains { $0.track.kind == .spoken } ? "part" : "song"
        return [CarSection(title: "\(next.count) \(what)\(next.count == 1 ? "" : "s") · \(Clock.length(next.reduce(0) { $0 + $1.track.duration }))", rows: rows)]
    }

    /// An album, a mix, a book …
    static func line(_ i: Item) -> CarRow {
        CarRow(title: i.title, detail: i.subtitle, symbol: i.kind.symbol, colour: .of(i.cover ?? i.kind.symbol), cover: i.cover, progress: i.progress, action: .play(i))
    }

    private static func song(_ t: Track, title: String, detail: [String], symbol: String, action: CarRow.Action) -> CarRow {
        CarRow(title: title, detail: detail.filter { !$0.isEmpty }.joined(separator: " · "), symbol: symbol, colour: .of(t.coverID), cover: t.coverID, action: action)
    }

    private static func buttons(_ picks: [Pick]) -> [CarRow] {
        picks.enumerated().map { i, p in CarRow(title: p.title, detail: p.subtitle, symbol: p.symbol, colour: buttonColour(i), action: .ask(p.text)) }
    }

    private static func buttonColour(_ i: Int) -> CarColour { .hue(Color.buttonHues[i % Color.buttonHues.count]) }
}
