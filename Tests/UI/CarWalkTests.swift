import XCTest

/// Drives through the car's screens and photographs them. The simulated phone is connected to a CarPlay screen (mock/carplay.sh).
/// Two programs of iOS draw what is on it, its home screen and the templates of all apps, so the test looks at those.
///
/// It is one long drive, as in a car: the app is started there, not on the phone. (CarPlay wouldn't connect to an app that the test
/// has ended and started again.)
final class CarWalkTests: XCTestCase {
    private let home = XCUIApplication(bundleIdentifier: "com.apple.CarPlayApp")
    private let car = XCUIApplication(bundleIdentifier: "com.apple.CarPlayTemplateUIHost")
    private let app = XCUIApplication()
    private let greeting = "for the best passenger there is"        // from mock/test-on.sh

    // MARK: helpers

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

    /// What the mock DJ does from now on (see mock/server.py). Empties its log, too.
    private func mock(_ json: String) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8095/mock")!)
        r.httpMethod = "POST"
        r.httpBody = Data(json.utf8)
        XCTAssertNotNil(fetch(r), "the mock server isn't there")
    }

    /// What the app has sent to the DJ.
    private func log(_ path: String) -> [[String: Any]] {
        guard let data = fetch(URLRequest(url: URL(string: "http://127.0.0.1:8095/log")!)),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return all.filter { $0["path"] as? String == path }.compactMap { $0["body"] as? [String: Any] }
    }

    private func photo(_ name: String, phone: Bool = false) {
        for (i, s) in XCUIScreen.screens.enumerated() where phone == (i == 0) {
            let a = XCTAttachment(screenshot: s.screenshot())
            a.name = "car-" + name
            a.lifetime = .keepAlways
            add(a)
        }
    }

    private func tree(_ name: String) {
        let a = XCTAttachment(string: car.debugDescription)
        a.name = "tree-" + name
        a.lifetime = .keepAlways
        add(a)
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    /// By its words or its name, whatever kind of element it is.
    private func thing(_ names: String..., in app: XCUIApplication? = nil) -> XCUIElement {
        (app ?? car).descendants(matching: .any).matching(NSPredicate(format: "label IN %@ OR identifier IN %@", names, names)).firstMatch
    }

    private func until(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            pause(0.3)
        }
        return true
    }

    @discardableResult
    private func see(_ e: XCUIElement, _ seconds: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let there = e.waitForExistence(timeout: seconds)
        if !there {
            photo("missing-" + what)
            tree("missing-" + what)
        }
        XCTAssertTrue(there, "not there: \(what)", file: file, line: line)
        return there
    }

    private func tap(_ names: String..., file: StaticString = #filePath, line: UInt = #line) {
        let e = car.descendants(matching: .any).matching(NSPredicate(format: "label IN %@ OR identifier IN %@", names, names)).firstMatch
        if see(e, 15, names[0], file: file, line: line) { e.tap() }
    }

    // MARK: the drive

    func testDrive() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CARDJ_CARPLAY"] == "1", "only with a CarPlay screen")
        continueAfterFailure = true
        mock(#"{"ahead": "wait", "many": true, "off": false}"#)
        XCTAssertGreaterThan(XCUIScreen.screens.count, 1, "no CarPlay screen")
        XCTAssertEqual(app.state, .notRunning, "the car has to start it")

        guard start() else { return }
        callOff()
        talk()
        library()
        talkWithALockedPhone()
        homeIsAway()
        XCTAssertNotEqual(app.state, .notRunning, "the app has ended")
    }

    private func start() -> Bool {
        let icon = thing("Car DJ", in: home)
        guard see(icon, 90, "icon") else { return false }
        photo("00-home")
        icon.tap()
        if !thing(greeting).waitForExistence(timeout: 15) { icon.tap() }         // a first touch may get lost
        see(thing(greeting), 15, "greeting")
        photo("01-greeting")
        XCTAssertTrue(until(12) { !thing(greeting).exists }, "the greeting stays")
        guard see(thing("Quick picks"), 15, "start page") else { return false }
        pause(1)
        photo("02-for-you")
        tree("02-for-you")
        return true
    }

    /// Cancel on the voice screen: the DJ never hears of it.
    private func callOff() {
        tap("Talk")
        see(thing("What would you like to hear?"), 10, "listening")
        photo("03-listening")
        tree("03-listening")
        tap("Cancel")
        XCTAssertTrue(until(8) { !thing("What would you like to hear?", "I'm listening").exists }, "the voice screen stays")
        pause(4)
        XCTAssertEqual(log("/v1/command").count, 0, "called off, but still listening")
        photo("04-called-off")
    }

    /// The scripted microphone hears something after 2.5 seconds, for 3 seconds.
    private func talk() {
        tap("Talk")
        see(thing("I'm listening"), 12, "speaking")
        photo("05-speaking")
        see(thing("One moment…"), 12, "working")
        photo("06-working")
        XCTAssertTrue(until(20) { !thing("One moment…").exists }, "the voice screen stays")
        pause(4)
        photo("07-now-playing")
        tree("07-now-playing")
        XCTAssertEqual(log("/v1/command").count, 2, "at the pause, and when it was clear that this was all")
        XCTAssertGreaterThanOrEqual(log("/v1/played").count, 1)

        tap("Up next")
        pause(3)
        photo("08-up-next")
        tree("08-up-next")
        let begun = log("/v1/played").count
        car.cells.element(boundBy: 1).tap()
        XCTAssertTrue(until(15) { log("/v1/played").count > begun }, "another song")
        pause(2)
        photo("09-another-song")
        tap("BackButton")
    }

    private func library() {
        tap("Library")
        pause(2)
        photo("10-library")
        tap("Albums")
        see(thing("Recently added"), 20, "albums")
        pause(4)
        photo("11-albums")
        tree("11-albums")
        tap("Blue Hours")
        XCTAssertTrue(until(15) { log("/v1/play").last?["kind"] as? String == "album" }, "the album is asked for")
        pause(4)
        photo("12-album-playing")
    }

    /// As in a pocket. (The app is opened on the phone first, so that it goes away there.)
    private func talkWithALockedPhone() {
        app.activate()
        pause(4)
        photo("13-phone", phone: true)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        pause(3)
        photo("14-phone-locked", phone: true)
        photo("15-car")
        tree("15-car")
        mock(#"{"ahead": "answer"}"#)
        tap("mic.fill", "Microphone", "microphone", "Dictate")
        see(thing("I'm listening"), 12, "speaking with a locked phone")
        photo("16-speaking")
        XCTAssertTrue(until(20) { log("/v1/command").count > 0 }, "a locked phone doesn't end the conversation")
        pause(5)
        photo("17-answered")
    }

    private func homeIsAway() {
        mock(#"{"off": true}"#)
        tap("mic.fill", "Microphone", "microphone", "Dictate")
        see(thing("I'm listening"), 12, "speaking without home")
        let message = car.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Can't reach your PC")).firstMatch
        see(message, 40, "message")
        photo("18-no-connection")
        tree("18-no-connection")
        XCTAssertTrue(until(15) { !message.exists }, "the message stays")
        photo("19-afterwards")
    }
}
