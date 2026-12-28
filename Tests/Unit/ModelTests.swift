import XCTest
@testable import CarDJ

final class ModelTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testAnswer() throws {
        let a = try decode(Answer.self, """
        {"request": 12, "intent": "play", "replace": "now", "ids": ["a", "b"], "start_at": 61.5, "long": true, "title": "Waves",
         "kind": "mix", "cover": "c", "summary": "Waves, by Corvo", "say": "Here's Waves.", "heard": "play waves", "undo": true, "seconds": 0.4,
         "tracks": [{"id": "a", "title": "Waves", "artist": "Corvo", "duration": 3600, "kind": "mix", "gain": -3.5, "liked": true, "year": 2001,
                     "part": "Part 1 of 2", "resume": 61.5, "start": 0.4, "end": 3590}],
         "choices": [{"kind": "artist", "key": "k", "title": "Wave", "subtitle": "12 songs"}], "action": null}
        """)
        XCTAssertEqual(a.request, 12)
        XCTAssertEqual(a.replace, .now)
        XCTAssertEqual(a.startAt, 61.5)
        XCTAssertTrue(a.long && a.undo)
        XCTAssertEqual(a.say, "Here's Waves.")
        XCTAssertEqual(a.queue.map(\.id), ["a", "b"])
        XCTAssertEqual(a.queue[0].gain, -3.5)
        XCTAssertEqual(a.queue[0].kind, .mix)
        XCTAssertEqual(a.queue[0].part, "Part 1 of 2")
        XCTAssertFalse(a.queue[1].known, "a song without details is a placeholder")
        XCTAssertEqual(a.choices.first?.kind, .artist)
        XCTAssertNil(a.action)
    }

    /// The service as it was before version 2: few fields, and the summary is what the DJ says.
    func testAnswerOfVersion1() throws {
        let a = try decode(Answer.self, #"{"intent": "play", "ids": ["a"], "replace": "now", "summary": "Some trance", "text": "x", "tracks": []}"#)
        XCTAssertEqual(a.say, "Some trance")
        XCTAssertFalse(a.long || a.undo)
        XCTAssertTrue(a.choices.isEmpty)
        let skip = try decode(Answer.self, #"{"intent": "skip", "ids": [], "replace": "now", "summary": "Skipping"}"#)
        XCTAssertNil(skip.say)
        let quiet = try decode(Answer.self, #"{"request": 3, "intent": "more", "replace": "append", "summary": "Trance"}"#)
        XCTAssertNil(quiet.say, "version 2 says nothing unless it sends say")
    }

    func testStartsInTheMiddle() throws {
        let a = try decode(Answer.self, #"{"request": 4, "replace": "now", "ids": ["a", "b", "c"], "start_index": 2, "start_at": 431, "long": true}"#)
        XCTAssertEqual(a.startIndex, 2)
        XCTAssertEqual(PlayQueue(a.queue, at: a.startIndex).played.count, 2)
        XCTAssertEqual(try decode(Answer.self, "{}").startIndex, 0)
        XCTAssertTrue(try decode(Answer.self, #"{"stale": true}"#).stale)
        let s = try decode(SessionState.self, #"{"title": "A book", "long": true, "pos": 1, "queue": [{"id": "a"}, {"id": "b"}]}"#)
        XCTAssertEqual(s.index, 1)
        XCTAssertEqual(s.queue.count, 2)
    }

    func testBrokenPartsAreLeftOut() throws {
        let a = try decode(Answer.self, #"""
        {"replace": "sideways", "ids": ["a"], "tracks": [{"title": "no id"}, {"id": "a", "title": 5, "duration": "long", "year": null}],
         "choices": [{"kind": "hologram", "key": "x"}, {"kind": "album", "key": "y", "title": "Y"}], "undo": "yes", "action": {"type": "dance"}}
        """#)
        XCTAssertEqual(a.replace, .nothing)
        XCTAssertEqual(a.tracks.count, 1)
        XCTAssertEqual(a.tracks[0].duration, 0)
        XCTAssertEqual(a.choices.map(\.key), ["x", "y"], "an unknown kind is still something to play")
        XCTAssertEqual(a.choices[0].kind.rawValue, "hologram")
        XCTAssertNil(a.action)
        XCTAssertFalse(a.undo)
    }

    func testActions() throws {
        func action(_ json: String) throws -> PlayerAction { try decode(PlayerAction.self, json) }
        XCTAssertEqual(try action(#"{"type": "seek_by", "seconds": -30}"#), .seekBy(-30))
        XCTAssertEqual(try action(#"{"type": "seek_to", "seconds": 600}"#), .seekTo(600))
        XCTAssertEqual(try action(#"{"type": "sleep", "minutes": 0}"#), .sleep(0))
        XCTAssertEqual(try action(#"{"type": "speed", "rate": 1.25}"#), .speed(1.25))
        XCTAssertEqual(try action(#"{"type": "volume", "by": -0.2}"#), .volume(by: -0.2))
        XCTAssertEqual(try action(#"{"type": "volume", "to": 0.5}"#), .volumeTo(0.5))
        XCTAssertEqual(try action(#"{"type": "volume", "to": 0}"#), .volumeTo(0))
        XCTAssertEqual(try action(#"{"type": "volume", "to": 40}"#), .volumeTo(1))
        XCTAssertThrowsError(try action(#"{"type": "volume"}"#))
        XCTAssertNil(try decode(Answer.self, #"{"intent": "volume", "action": {"type": "volume"}}"#).action, "nothing happens")
        XCTAssertEqual(try action(#"{"type": "previous"}"#), .previous)
        XCTAssertThrowsError(try action(#"{"type": "explode"}"#))
    }

    func testHome() throws {
        let h = try decode(Home.self, #"""
        {"greeting": "Good evening", "continue": [{"kind": "spoken", "key": "1", "title": "A book", "progress": 0.4}],
         "picks": [{"title": "Trance", "symbol": "car.fill", "text": "play trance"}, {"title": "no text"}],
         "recent": [{"text": "play jazz", "ago": "today"}], "shelves": [{"id": "album", "title": "Albums", "items": [], "total": 1203}]}
        """#)
        XCTAssertEqual(h.unfinished.first?.progress, 0.4)
        XCTAssertEqual(h.picks.count, 1)
        XCTAssertEqual(h.shelves.first?.total, 1203)
        XCTAssertEqual(h.recent.first?.name, "Play jazz")
        XCTAssertEqual(Recent(text: "play some Reggae", title: "Reggae").name, "Reggae")
        // what is kept on the phone comes back the same
        XCTAssertEqual(try decode(Home.self, String(decoding: JSONEncoder().encode(h), as: UTF8.self)), h)
        XCTAssertEqual(try decode(Home.self, "{}"), Home())
    }

    func testTimes() {
        XCTAssertEqual(Clock.text(187), "3:07")
        XCTAssertEqual(Clock.text(3765), "1:02:45")
        XCTAssertEqual(Clock.text(-3), "0:00")
        XCTAssertEqual(Clock.text(.nan), "0:00")
        XCTAssertEqual(Clock.length(4320), "1 h 12 min")
        XCTAssertEqual(Clock.length(20), "1 min")
    }

    func testAddresses() {
        XCTAssertEqual(Settings.address(" my-pc:8095/ "), "http://my-pc:8095")
        XCTAssertEqual(Settings.address("https://music.example//"), "https://music.example")
        XCTAssertEqual(Settings.address("  "), "")
    }

    func testEventLines() throws {
        guard case .heard(let words)? = try DJClient.event(#"{"event": "heard", "text": "play jazz"}"#) else { return XCTFail("heard") }
        XCTAssertEqual(words, "play jazz")
        guard case .first(let t, let title)? = try DJClient.event(#"{"event": "first", "id": "a", "tracks": [{"id": "a", "title": "A"}]}"#) else { return XCTFail("first") }
        XCTAssertEqual(t.title, "A")
        XCTAssertNil(title)
        guard case .result(let a)? = try DJClient.event(#"{"event": "result", "ids": ["a"], "replace": "now"}"#) else { return XCTFail("result") }
        XCTAssertEqual(a.ids, ["a"])
        guard case .wait(nil)? = try DJClient.event(#"{"event": "wait"}"#) else { return XCTFail("wait") }
        guard case .wait(let pause?)? = try DJClient.event(#"{"event": "wait", "pause": 0.85}"#) else { return XCTFail("wait") }
        XCTAssertEqual(pause, 0.85)
        XCTAssertNil(try DJClient.event("half a li"))
        XCTAssertNil(try DJClient.event(#"{"event": "something new"}"#))
        XCTAssertThrowsError(try DJClient.event(#"{"event": "error", "summary": "no"}"#)) { XCTAssertEqual($0 as? AppError, .server("no")) }
    }

    func testMultipart() {
        let m = DJClient.multipart(fields: ["session": "s1", "source": "mic"], audio: [Data("one".utf8), Data("two".utf8)])
        let text = String(decoding: m.body, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("--\(m.boundary)\r\nContent-Disposition: form-data; name=\"session\"\r\n\r\ns1\r\n"))
        for (i, words) in ["one", "two"].enumerated() {
            XCTAssertTrue(text.contains("name=\"audio\"; filename=\"request-\(i + 1).m4a\"\r\nContent-Type: audio/mp4\r\n\r\n\(words)\r\n--\(m.boundary)"))
        }
        XCTAssertTrue(text.hasSuffix("\r\n--\(m.boundary)--\r\n"))
    }

    func testHealth() throws {
        XCTAssertEqual(try decode(Health.self, #"{"ok": true, "tracks": 5, "version": "2.0"}"#).major, 2)
        XCTAssertEqual(try decode(Health.self, #"{"ok": true, "tracks": 5}"#).major, 1)
    }

    func testReportedTimes() {
        var t = ResponseTimes(listening: 2500, cuts: 1, ahead: true)
        t.wordToAnswer = 640
        XCTAssertEqual(t.report["last_word_to_answer"] as? Int, 640)
        XCTAssertEqual(t.report["ahead"] as? Int, 1)
        XCTAssertFalse(t.report.keys.contains("tap_to_send"), "what wasn't measured is left out")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(t.report))
    }

    func testErrorsInWords() {
        XCTAssertEqual(AppError.from(URLError(.notConnectedToInternet)), .noNetwork)
        XCTAssertEqual(AppError.from(URLError(.timedOut)), .homeUnreachable)
        XCTAssertTrue(AppError.from(URLError(.cannotConnectToHost)).isConnection)
        XCTAssertFalse(AppError.wrongToken.isConnection)
    }
}
