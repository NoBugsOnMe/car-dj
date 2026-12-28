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

    /// What the app has sent to the DJ since the test began.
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

    private func labelled(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    @discardableResult
    private func wait(_ e: XCUIElement, _ seconds: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let there = e.waitForExistence(timeout: seconds)
        if !there {
            photo("missing-" + what)
            tree("missing-" + what)
        }
        XCTAssertTrue(there, "not there: \(what)", file: file, line: line)
        return there
    }

    private func gone(_ e: XCUIElement, _ seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while e.exists {
            if Date() > end { return false }
            pause(0.3)
        }
        return true
    }

    private func tap(_ text: String, _ seconds: Double = 15, file: StaticString = #filePath, line: UInt = #line) {
        let e = labelled(car, text)
        if wait(e, seconds, text, file: file, line: line) { e.tap() }
    }

    func testDrive() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CARDJ_CARPLAY"] == "1", "only with a CarPlay screen")
        continueAfterFailure = true
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8095/mock")!)
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"ahead": "wait"}"#.utf8)
        XCTAssertNotNil(fetch(r), "the mock server isn't there")
        XCTAssertGreaterThan(XCUIScreen.screens.count, 1, "no CarPlay screen")
        XCTAssertEqual(app.state, .notRunning, "the car has to start it")

        let icon = labelled(home, "Car DJ")
        guard wait(icon, 90, "icon") else { return }
        photo("00-home")
        icon.tap()

        // the greeting, which goes by itself
        let greeting = labelled(car, "for the best passenger there is")
        wait(greeting, 25, "greeting")
        photo("01-greeting")
        tree("01-greeting")
        XCTAssertTrue(gone(greeting, 12), "the greeting stays")
        wait(labelled(car, "Quick picks"), 15, "start page")
        pause(1)
        photo("02-for-you")
        tree("02-for-you")

        // talking: the scripted microphone hears something after 2.5 seconds, for 3 seconds
        tap("Talk")
        wait(labelled(car, "What would you like to hear?"), 8, "listening")
        photo("03-listening")
        tree("03-listening")
        wait(labelled(car, "I'm listening"), 8, "speaking")
        photo("04-speaking")
        wait(labelled(car, "One moment…"), 10, "working")
        photo("05-working")
        XCTAssertTrue(gone(labelled(car, "One moment…"), 15), "the voice screen stays")
        pause(4)
        photo("06-now-playing")
        tree("06-now-playing")
        XCTAssertGreaterThanOrEqual(log("/v1/command").count, 1)

        tap("Up next")
        pause(3)
        photo("07-up-next")
        tree("07-up-next")
        print("app is \(app.state.rawValue), songs begun: \(log("/v1/played").count), calls: \(log("/v1/command"))")
        XCTAssertNotEqual(app.state, .notRunning, "the app has ended")

        // meanwhile on the phone
        app.activate()
        pause(4)
        photo("08-phone", phone: true)
        photo("09-car-with-phone")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        pause(3)
        photo("10-locked", phone: true)
        photo("11-car-with-locked-phone")
        XCTAssertNotEqual(app.state, .notRunning, "the app has ended")
        print("app with a locked phone is \(app.state.rawValue)")
    }
}
