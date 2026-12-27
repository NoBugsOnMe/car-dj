import XCTest
@testable import CarDJ

final class QueueTests: XCTestCase {
    private func songs(_ ids: String) -> [Track] { ids.map { Track(id: String($0), title: "Song \($0)") } }
    private func text(_ q: PlayQueue) -> String { q.ids.joined() }

    func testStartAndMove() {
        var q = PlayQueue(songs("abcd"), at: 1)
        XCTAssertEqual(q.current?.track.id, "b")
        XCTAssertEqual(q.next?.track.id, "c")
        XCTAssertEqual(q.played.map(\.track.id), ["a"])
        XCTAssertTrue(q.advance(to: q.entries[2].id))
        XCTAssertEqual(q.index, 2)
        XCTAssertFalse(q.advance(to: q.entries[2].id), "already there")
        XCTAssertFalse(q.go(to: 9))
        XCTAssertEqual(PlayQueue([], at: 3).index, -1)
        XCTAssertEqual(PlayQueue(songs("ab"), at: 7).index, 1)
    }

    func testNewUpcomingKeepsWhatWasPlayed() {
        var q = PlayQueue(songs("abcd"), at: 1)
        let now = q.current?.id
        q.replaceUpcoming(songs("xy"))
        XCTAssertEqual(text(q), "abxy")
        XCTAssertEqual(q.current?.id, now)
        var empty = PlayQueue()
        empty.replaceUpcoming(songs("xy"))
        XCTAssertEqual(empty.current?.track.id, "x")
    }

    func testAppendSkipsSongsAlreadyThere() {
        var q = PlayQueue(songs("abc"))
        q.append(songs("bcde"))
        XCTAssertEqual(text(q), "abcde")
        var empty = PlayQueue()
        empty.append(songs("a"))
        XCTAssertEqual(empty.index, 0)
    }

    func testSameSongTwice() {
        var q = PlayQueue(songs("aba"))
        XCTAssertTrue(q.advance(to: q.entries[2].id))
        XCTAssertEqual(q.index, 2, "the second time, not the first")
    }

    func testReorder() {
        var q = PlayQueue(songs("abcdef"), at: 1)       // next up: c d e f
        q.moveUpcoming(from: [0], to: 3)                  // c behind e, as List reports it
        XCTAssertEqual(text(q), "abdecf")
        q.moveUpcoming(from: [3], to: 0)                  // f to the front
        XCTAssertEqual(text(q), "abfdec")
        q.moveUpcoming(from: [0, 2], to: 4)
        XCTAssertEqual(text(q), "abdcfe")
        q.moveUpcoming(from: [9], to: 0)
        XCTAssertEqual(text(q), "abdcfe")
        XCTAssertEqual(q.current?.track.id, "b")
    }

    func testRemove() {
        var q = PlayQueue(songs("abcd"), at: 2)
        q.remove([q.entries[0].id, q.entries[3].id, q.entries[2].id])
        XCTAssertEqual(text(q), "bc", "the song that is on stays")
        XCTAssertEqual(q.current?.track.id, "c")
        q.insertNext(songs("xy"))
        XCTAssertEqual(text(q), "bcxy")
        q.removeUpcoming()
        XCTAssertEqual(text(q), "bc")
    }

    func testShuffleKeepsTheSongs() {
        var q = PlayQueue(songs("abcdefghij"), at: 3)
        q.shuffleUpcoming()
        XCTAssertEqual(q.current?.track.id, "d")
        XCTAssertTrue(text(q).hasPrefix("abcd"))
        XCTAssertEqual(q.ids.sorted().joined(), "abcdefghij")
    }

    func testDetailsArriveLater() {
        var q = PlayQueue([Track(id: "a"), Track(id: "b")])
        q.update("b") { $0.title = "B"; $0.liked = true }
        XCTAssertEqual(q.entries[1].track.title, "B")
        XCTAssertFalse(q.entries[0].track.known)
    }

    func testSurvivesSaving() throws {
        let q = PlayQueue(songs("abc"), at: 1)
        XCTAssertEqual(try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q)), q)
    }
}
