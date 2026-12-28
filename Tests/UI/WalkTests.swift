import XCTest

/// Walks through the app against mock/server.py and photographs every screen. The pictures are the artifact "screenshots".
final class WalkTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
    }

    /// `atPause`: what the mock DJ does with a request that comes at the first pause ("answer", "wait", "slow", "fail").
    private func start(_ extra: [String: String] = [:], arguments: [String] = [], atPause: String = "answer") {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8095/mock")!)
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"ahead": "\#(atPause)"}"#.utf8)
        XCTAssertNotNil(fetch(r), "the mock server isn't there")
        app = XCUIApplication()
        app.launchEnvironment = ["CARDJ_DJ_URL": "http://127.0.0.1:8095", "CARDJ_ND_URL": "http://127.0.0.1:4533", "CARDJ_USER": "listener",
                                 "CARDJ_PASSWORD": "secret", "CARDJ_TOKEN": "mock-token", "CARDJ_FAKE_MIC": "1", "CARDJ_RESET": "1"]
            .merging(extra) { _, new in new }
        app.launchArguments = arguments
        app.launch()
    }

    private func fetch(_ r: URLRequest) -> Data? {
        var out: Data?
        let done = expectation(description: "mock server")
        URLSession.shared.dataTask(with: r) { data, _, _ in
            out = data
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return out
    }

    /// What the app has sent to the DJ since it started: (path, fields).
    private func log(_ path: String) -> [[String: Any]] {
        guard let data = fetch(URLRequest(url: URL(string: "http://127.0.0.1:8095/log")!)),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return all.filter { $0["path"] as? String == path }.compactMap { ($0["body"] as? [String: Any])?.merging(["parts": $0["audio"] ?? 0]) { a, _ in a } }
    }

    private func photo(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @discardableResult
    private func wait(_ e: XCUIElement, _ seconds: Double = 12, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let there = e.waitForExistence(timeout: seconds)
        if !there {
            photo("missing-" + (what.isEmpty ? "element" : what))
            describe("missing-" + what)
        }
        XCTAssertTrue(there, "not there: \(what) \(e)", file: file, line: line)
        return there
    }

    /// What is on the screen, in words: for finding out what went wrong.
    private func describe(_ name: String) {
        let a = XCTAttachment(string: app.debugDescription)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Closes the DJ's answer and makes sure that touches get through.
    private func closeCard() {
        app.buttons["Close"].firstMatch.tap()
        let gone = app.buttons["Close"].firstMatch.waitForNonExistence(4)
        if !gone { describe("card-stays") }
        XCTAssertTrue(gone, "the card is still there: the touch didn't get through")
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    /// Until it is in the middle of the screen, clear of the bars above and below.
    private func scroll(to e: XCUIElement) {
        let window = app.windows.firstMatch.frame
        for _ in 0..<8 {
            if e.exists && e.frame.midY > window.height * 0.25 && e.frame.midY < window.height * 0.75 { return }
            let up = !e.exists || e.frame.midY > window.height / 2
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.65 : 0.4))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.35 : 0.6)))
            pause(0.6)
        }
    }

    /// By identifier, whatever kind of element SwiftUI makes of it.
    private var mic: XCUIElement { app.descendants(matching: .any).matching(identifier: "mic").firstMatch }
    private var position: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Position'")).firstMatch }

    private func seconds(_ e: XCUIElement) -> Int {
        let parts = (e.value as? String ?? "").components(separatedBy: " of ").first?.split(separator: ":").compactMap { Int($0) } ?? []
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private func ask(_ words: String) {
        app.buttons["Library"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        guard wait(field, 8, "search field") else { return }
        field.tap()
        field.typeText(words)
        let ask = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Ask the DJ'")).firstMatch
        if wait(ask, 8, "ask the DJ") { ask.tap() }
    }

    // MARK: the tests

    func test1TalkAndListen() {
        start(atPause: "wait")
        guard wait(mic, 20, "microphone") else { return }
        pause(2)
        photo("01-welcome")

        mic.tap()
        wait(app.staticTexts["What would you like to hear?"], 4, "listening")
        photo("02-listening")
        wait(app.staticTexts["I'm listening"], 6, "speaking")
        photo("03-speaking")
        // it stops by itself; the DJ says what it understood
        wait(app.staticTexts["“play some night drive music”"].firstMatch, 10, "heard")
        photo("04-understood")
        wait(app.buttons["Neon Harbour"].firstMatch, 12, "choices")
        pause(1)
        photo("05-answer")
        let calls = log("/v1/command")
        XCTAssertEqual(calls.count, 2, "at the pause, and when it was clear that this was all")
        XCTAssertEqual(calls.first?["ahead"] as? String, "1")
        XCTAssertNil(calls.last?["ahead"])
        XCTAssertEqual(calls.first?["ticket"] as? String, calls.last?["ticket"] as? String)

        // the music really moves
        wait(position, 5, "position")
        let before = seconds(position)
        pause(4)
        let after = seconds(position)
        XCTAssertGreaterThan(after, before, "the song doesn't advance (\(before) → \(after))")

        closeCard()
        pause(1)
        photo("06-now-playing")

        app.buttons["Add to favorites"].firstMatch.tap()
        pause(0.5)
        photo("07-liked")
        app.buttons["Next"].firstMatch.tap()
        pause(2.5)
        app.buttons["Livelier"].firstMatch.tap()
        wait(app.buttons["Back to what was playing"].firstMatch, 8, "undo")
        photo("08-adjusted")
        closeCard()

        app.buttons["Up next"].firstMatch.tap()
        wait(app.staticTexts["Now playing"], 5, "queue")
        pause(1.5)
        photo("09-queue")
        app.buttons["Done"].firstMatch.tap()

        pause(0.8)
        app.buttons["More"].firstMatch.tap()
        wait(app.staticTexts["Sleep timer"], 5, "more")
        pause(1)
        photo("10-more")
        app.buttons["30 min"].firstMatch.tap()
        pause(1)
        photo("11-sleep-timer")
    }

    func test2Library() {
        start()
        guard wait(mic, 20, "microphone") else { return }
        app.buttons["Library"].firstMatch.tap()
        wait(app.staticTexts["Continue listening"], 10, "library")
        pause(2.5)
        photo("20-library")
        app.swipeUp()
        pause(1.5)
        photo("21-library-shelves")
        app.swipeUp()
        pause(1.5)
        photo("22-library-more")
        app.swipeUp()
        app.swipeUp()
        pause(1)
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Styles'")).firstMatch, 4, "styles")
        photo("22-library-styles")
        for _ in 0..<6 { app.swipeDown() }

        // pin a request, then change its button
        app.buttons["My buttons"].firstMatch.tap()
        let request = app.collectionViews.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Trip Hop'")).firstMatch
        if wait(request, 5, "recent request") { request.tap() }
        let pencil = app.buttons["Change Trip Hop"].firstMatch
        if wait(pencil, 4, "change button") { pencil.tap() }
        pause(0.6)
        photo("28-my-buttons")
        app.navigationBars["My buttons"].buttons["Done"].tap()
        pause(0.8)
        let field = app.searchFields.firstMatch
        wait(field, 5, "search field")
        field.tap()
        field.typeText("neon")
        wait(app.staticTexts["Songs"], 8, "search results")
        pause(1.5)
        photo("23-search")
        let artist = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Neon Harbour'")).firstMatch
        if wait(artist, 4, "artist") { artist.tap() }
        wait(app.buttons["Shuffle"].firstMatch, 8, "artist page")
        pause(2)
        photo("24-artist")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        pause(0.8)
        if app.buttons["Cancel"].firstMatch.exists && app.buttons["Cancel"].firstMatch.isHittable { app.buttons["Cancel"].firstMatch.tap() }
        pause(0.8)

        let albums = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Albums'")).firstMatch
        scroll(to: albums)
        if wait(albums, 5, "albums") { albums.tap() }
        wait(app.textFields["Filter"], 6, "album list")
        pause(2.5)
        photo("25-albums")
        let album = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Blue Hours'")).firstMatch
        if wait(album, 5, "album") { album.tap() }
        wait(app.buttons["Shuffle"].firstMatch, 6, "album page")
        pause(2)
        photo("26-album")
        app.buttons["Shuffle"].firstMatch.tap()
        wait(app.buttons["Pause"].firstMatch, 8, "playing")
        pause(2.5)
        photo("27-album-playing")
    }

    func test3BookAndMix() {
        start()
        guard wait(mic, 20, "microphone") else { return }
        ask("continue my book")
        wait(app.buttons["Back 15 seconds"], 10, "book")
        pause(3)
        photo("30-book")
        XCTAssertGreaterThan(seconds(position), 750, "the book goes on where it was left")
        app.buttons["Forward 30 seconds"].tap()
        pause(3)
        XCTAssertGreaterThan(seconds(position), 775)
        if app.buttons["Close"].exists { closeCard() }
        pause(1)
        photo("31-book-clean")
        ask("play a dj mix")
        wait(app.staticTexts["Midnight Express 12"].firstMatch, 10, "mix")
        pause(2.5)
        photo("32-mix")
    }

    func test4Settings() {
        start()
        guard wait(mic, 20, "microphone") else { return }
        app.buttons["Settings"].firstMatch.tap()
        wait(app.staticTexts["Connected to home"], 10, "settings")
        app.staticTexts["Connected to home"].firstMatch.tap()
        let test = app.buttons["Test the connection"].firstMatch
        if wait(test, 5, "connection test") { test.tap() }
        wait(app.staticTexts["Signed in as listener"], 10, "test result")
        photo("44-connection")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        pause(1)
        photo("40-settings")
        for i in 1...3 {
            app.swipeUp()
            pause(0.8)
            photo("4\(i)-settings")
        }
    }

    func test5FirstStartAndNews() {
        start(["CARDJ_DJ_URL": "", "CARDJ_ND_URL": "", "CARDJ_USER": "", "CARDJ_PASSWORD": "", "CARDJ_TOKEN": ""])
        wait(app.staticTexts["Welcome to Car DJ"], 15, "setup")
        pause(1)
        photo("50-setup")
        app.terminate()
        start(["CARDJ_NEWS": "1"])
        wait(app.buttons["Let's go"], 15, "news")
        pause(1)
        photo("51-whats-new")
        app.buttons["Let's go"].tap()
        wait(mic, 5, "microphone")
    }

    func test6HomeOutOfReach() {
        start(["CARDJ_DJ_URL": "http://127.0.0.1:9", "CARDJ_ND_URL": "http://127.0.0.1:9"])
        guard wait(mic, 20, "microphone") else { return }
        wait(app.staticTexts["Can't reach home"], 15, "offline hint")
        mic.tap()
        wait(app.buttons["Try again"].firstMatch, 25, "try again")
        pause(1)
        photo("60-offline")
        app.buttons["Library"].firstMatch.tap()
        pause(2)
        photo("61-offline-library")
    }

    func test7Landscape() {
        start()
        guard wait(mic, 20, "microphone") else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(1.5)
        photo("70-landscape-welcome")
        mic.tap()
        wait(app.staticTexts["I'm listening"], 8, "speaking")
        photo("71-landscape-listening")
        wait(app.buttons["Neon Harbour"].firstMatch, 14, "choices")
        pause(1)
        photo("72-landscape-answer")
        // the answer to what was sent at the first pause was used
        XCTAssertEqual(log("/v1/command").count, 1)
        pause(1.5)
        let times = log("/v1/metrics").last ?? [:]
        XCTAssertEqual(times["ahead"] as? Int, 1, "\(times)")
        XCTAssertLessThan(times["last_word_to_answer"] as? Int ?? 9999, 1500, "\(times)")
        print("times of a spoken request: \(times)")
        closeCard()
        pause(1)
        photo("73-landscape-now-playing")
        app.buttons["Library"].firstMatch.tap()
        pause(2.5)
        photo("74-landscape-library")
        app.buttons["Done"].firstMatch.tap()
        pause(1)
        app.buttons["Up next"].firstMatch.tap()
        pause(1.5)
        photo("75-landscape-queue")
    }

    func test8LargeText() {
        start(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        guard wait(mic, 20, "microphone") else { return }
        pause(1.5)
        photo("80-large-welcome")
        mic.tap()
        wait(app.buttons["Neon Harbour"].firstMatch, 16, "choices")
        pause(1)
        photo("81-large-answer")
        closeCard()
        pause(1)
        photo("82-large-now-playing")
        app.buttons["Library"].firstMatch.tap()
        pause(2.5)
        photo("83-large-library")
        app.buttons["Done"].firstMatch.tap()
        pause(1)
        app.buttons["Settings"].firstMatch.tap()
        pause(1.5)
        photo("84-large-settings")
    }
}

private extension XCUIElement {
    func waitForNonExistence(_ seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while exists {
            if Date() > end { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return true
    }
}
