import Foundation

/// The list of songs and where we are in it. Pure bookkeeping, no audio: the player acts on what changes.
struct PlayQueue: Equatable, Codable {
    struct Entry: Identifiable, Equatable, Codable {
        /// The same song can be in the queue twice, so rows have their own identity.
        let id: UUID
        var track: Track

        init(_ track: Track) {
            id = UUID()
            self.track = track
        }
    }

    private(set) var entries: [Entry] = []
    private(set) var index = -1

    init() {}

    init(_ tracks: [Track], at index: Int = 0) {
        entries = tracks.map(Entry.init)
        self.index = entries.isEmpty ? -1 : min(max(0, index), entries.count - 1)
    }

    var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    var next: Entry? { entries.indices.contains(index + 1) ? entries[index + 1] : nil }
    var upcoming: ArraySlice<Entry> { index + 1 < entries.count ? entries[(index + 1)...] : [] }
    var played: ArraySlice<Entry> { index > 0 ? entries[..<index] : [] }
    var ids: [String] { entries.map(\.track.id) }

    mutating func go(to i: Int) -> Bool {
        guard entries.indices.contains(i) else { return false }
        index = i
        return true
    }

    /// The audio moved on by itself to `entry`.
    mutating func advance(to entry: UUID) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == entry }), i != index else { return false }
        index = i
        return true
    }

    /// Keep the current song (and what was played), then these.
    mutating func replaceUpcoming(_ tracks: [Track]) {
        guard index >= 0 else {
            self = PlayQueue(tracks)
            return
        }
        entries = Array(entries[...index]) + tracks.map(Entry.init)
    }

    /// Adds songs that aren't in the queue yet.
    mutating func append(_ tracks: [Track]) {
        let have = Set(ids)
        entries += tracks.filter { !have.contains($0.id) }.map(Entry.init)
        if index < 0 && !entries.isEmpty { index = 0 }
    }

    mutating func insertNext(_ tracks: [Track]) {
        guard index >= 0 else {
            self = PlayQueue(tracks)
            return
        }
        entries.insert(contentsOf: tracks.map(Entry.init), at: index + 1)
    }

    /// Moves rows of the "next up" list (positions counted from the song after the current one).
    mutating func moveUpcoming(from: IndexSet, to: Int) {
        var list = Array(upcoming)
        let moving = from.filter { list.indices.contains($0) }.map { list[$0] }
        guard !moving.isEmpty else { return }
        let target = min(max(0, to), list.count) - from.filter { $0 < to }.count
        list = list.enumerated().filter { !from.contains($0.offset) }.map(\.element)
        list.insert(contentsOf: moving, at: min(max(0, target), list.count))
        entries = Array(entries[...index]) + list
    }

    /// Removes rows; the current song stays.
    mutating func remove(_ remove: Set<UUID>) {
        guard let current else { return }
        entries.removeAll { remove.contains($0.id) && $0.id != current.id }
        index = entries.firstIndex { $0.id == current.id } ?? -1
    }

    mutating func removeUpcoming() {
        guard index >= 0 else { return }
        entries = Array(entries[...index])
    }

    mutating func shuffleUpcoming() {
        guard index >= 0 else { return }
        entries = Array(entries[...index]) + entries[(index + 1)...].shuffled()
    }

    /// Fresh details for a song, wherever it is in the queue.
    mutating func update(_ id: String, _ change: (inout Track) -> Void) {
        for i in entries.indices where entries[i].track.id == id { change(&entries[i].track) }
    }
}
