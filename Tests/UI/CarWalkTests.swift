import XCTest

/// Walks through the car's screens and photographs them: the phone is connected to a CarPlay screen (mock/carplay.sh). Two programs of
/// iOS draw what is on it, its home screen and the templates of all apps, so the test looks at those.
///
/// It is one long walk, because CarPlay doesn't connect to an app that the test has ended and started again.
final class CarWalkTests: XCTestCase {
    private let home = XCUIApplication(bundleIdentifier: "com.apple.CarPlayApp")
    private let car = XCUIApplication(bundleIdentifier: "com.apple.CarPlayTemplateUIHost")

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

    /// What the app has sent to the DJ since it started.
    private func log(_ path: String) -> [[String: Any]] {
        guard let data = fetch(URLRequest(url: URL(string: "http://127.0.0.1:8095/log")!)),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return all.filter { $0["path"] as? String == path }.compactMap { $0["body"] as? [String: Any] }
    }

    private func photo(_ name: String) {
        for (i, s) in XCUIScreen.screens.enumerated() where i > 0 {
            let a = XCTAttachment(screenshot: s.screenshot())
            a.name = "car-" + name
            a.lifetime = .keepAlways
            add(a)
        }
    }

    private func tree(_ name: String) {
        let a = XCTAttachment(string: "HOME\n\(home.debugDescription)\n\nTEMPLATES\n\(car.debugDescription)")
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

    private func tap(_ text: String, _ seconds: Double = 15, file: StaticString = #filePath, line: UInt = #line) {
        let e = labelled(car, text)
        if wait(e, seconds, text, file: file, line: line) { e.tap() }
    }

    func testDrive() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CARDJ_CARPLAY"] == "1", "only with a CarPlay screen")
        continueAfterFailure = true
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8095/mock")!)
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"ahead": "answer"}"#.utf8)
        XCTAssertNotNil(fetch(r), "the mock server isn't there")

        let app = XCUIApplication()
        app.launchEnvironment = ["CARDJ_DJ_URL": "http://127.0.0.1:8095", "CARDJ_ND_URL": "http://127.0.0.1:4533", "CARDJ_USER": "listener",
                                 "CARDJ_PASSWORD": "secret", "CARDJ_TOKEN": "mock-token", "CARDJ_FAKE_MIC": "1", "CARDJ_RESET": "1",
                                 "CARDJ_CAR_GREETING": "for the best passenger there is"]
        app.launch()
        XCTAssertGreaterThan(XCUIScreen.screens.count, 1, "no CarPlay screen")
        pause(3)
        photo("00-home")
        tree("00-home")

        let icon = labelled(home, "Car DJ")
        guard wait(icon, 90, "icon") else { return }
        icon.tap()
        wait(labelled(car, "for the best passenger there is"), 20, "greeting")
        photo("01-greeting")
        tree("01-greeting")
        pause(6)
        wait(labelled(car, "Talk"), 15, "start page")
        photo("02-for-you")
        tree("02-for-you")

        tap("Library")
        pause(2)
        photo("03-library")
        tap("Albums")
        pause(4)
        photo("04-albums")
        tree("04-albums")
        tap("Blue Hours")
        pause(5)
        photo("05-now-playing")
        tree("05-now-playing")
        XCTAssertEqual(log("/v1/play").last?["kind"] as? String, "album")

        tap("Up next")
        pause(3)
        photo("06-up-next")
        tree("06-up-next")
        tap("One More Coffee")
        pause(4)
        photo("07-another-song")
        print("app is \(app.state.rawValue), sent: \(log("/v1/played").count) songs")
        XCTAssertNotEqual(app.state, .notRunning, "the app has ended")
    }
}
