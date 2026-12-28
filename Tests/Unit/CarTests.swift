import CarPlay
import XCTest
@testable import CarDJ

/// What the DJ sends, as lines on the car's screen.
@MainActor
final class CarRowTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testAnItemBecomesALine() async throws {
        let mix = try decode(Item.self, #"{"kind": "mix", "key": "m1", "title": "Sunset Terrace", "subtitle": "Lena Vox · 62 min", "cover": "c1", "progress": 0.38}"#)
        let row = CarLists.line(mix)
        XCTAssertEqual(row.cover, "c1")
        var chosen: [CarRow.Action] = []
        let item = row.item(picture: CarPictures.tile(row.symbol, row.colour)) { action, done in
            chosen.append(action)
            done()
        }
        XCTAssertEqual(item.text, "Sunset Terrace")
        XCTAssertEqual(item.detailText, "Lena Vox · 62 min")
        XCTAssertEqual(item.playbackProgress, 0.38, accuracy: 0.001)
        XCTAssertEqual(item.accessoryType, .none)
        XCTAssertNotNil(item.image)
        let done = expectation(description: "the car hears that it is done")
        item.handler?(item) { done.fulfill() }
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(chosen, [.play(mix)], "the same item goes back to the DJ")
    }

    func testAnItemWithLittleInIt() throws {
        let odd = try decode(Item.self, #"{"kind": "hologram", "key": "x", "title": "Something new"}"#)
        let row = CarLists.line(odd), item = row.item(picture: nil) { _, _ in }
        XCTAssertEqual(row.action, .play(odd), "a kind this app doesn't know is played like all the others")
        XCTAssertNil(item.detailText)
        XCTAssertEqual(item.playbackProgress, 0)
    }

    func testStartPage() throws {
        let home = try decode(Home.self, #"""
        {"continue": [{"kind": "spoken", "key": "b", "title": "A book", "subtitle": "Part 3 of 9", "progress": 0.4}],
         "picks": [{"title": "Night drive", "subtitle": "Slow and warm", "symbol": "moon.stars.fill", "text": "play some night drive music"}],
         "recent": [{"text": "play some trip hop", "title": "Trip Hop", "ago": "yesterday"}, {"text": "play jazz"}]}
        """#)
        let s = CarLists.forYou(.init(home: home, picks: home.picks, presets: [Pick(title: "My trance", text: "play trance")], recent: home.recent))
        XCTAssertEqual(s.map(\.title), [nil, "My buttons", "Continue listening", "Quick picks", "Ask again"])
        XCTAssertEqual(s[0].rows.map(\.action), [.talk], "talking comes first")
        XCTAssertEqual(s[1].rows.map(\.action), [.ask("play trance")])
        XCTAssertEqual(s[2].rows.map(\.action), home.unfinished.map { .play($0) })
        XCTAssertEqual(s[2].rows.first?.progress, 0.4)
        XCTAssertEqual(s[3].rows.first?.detail, "Slow and warm")
        XCTAssertEqual(s[3].rows.first?.action, .ask("play some night drive music"), "the words, not the name of the button")
        XCTAssertEqual(s[4].rows.map(\.title), ["Trip Hop", "Play jazz"])
        XCTAssertEqual(s[4].rows.first?.action, .ask("play some trip hop"))
        XCTAssertEqual(CarLists.forYou(.init()).flatMap(\.rows).map(\.action), [.talk], "without the DJ: at least that")
    }

    func testPausedAndOutOfReach() {
        let song = Track(id: "a", title: "Slow Tide", artist: "Neon Harbour", cover: "c")
        let paused = CarLists.forYou(.init(paused: song))
        XCTAssertEqual(paused[0].rows.map(\.action), [.talk, .resume])
        XCTAssertEqual(paused[0].rows[1].detail, "Slow Tide · Neon Harbour")
        XCTAssertEqual(paused[0].rows[1].cover, "c")

        let away = CarLists.forYou(.init(problem: .homeUnreachable, saved: 1200))
        XCTAssertEqual(away[0].rows.map(\.action), [.talk], "stays where it is")
        XCTAssertEqual(away[1].title, "Can't reach home")
        XCTAssertEqual(away[1].rows.map(\.action), [.playSaved, .checkConnection])
        XCTAssertTrue(away[1].rows[0].detail.hasSuffix(" on this phone"))
        XCTAssertEqual(CarLists.forYou(.init(problem: .noNetwork))[1].rows.map(\.action), [.checkConnection], "nothing saved, nothing to offer")
    }

    func testLibrary() throws {
        let home = try decode(Home.self, #"""
        {"shelves": [{"id": "mix", "title": "DJ Mixes", "items": [], "total": 455}, {"id": "album", "title": "Albums", "items": [], "total": 1203},
                     {"id": "station", "title": "Stations", "items": [], "total": 0}, {"id": "artist", "title": "Artists", "items": [], "total": 4781}]}
        """#)
        let rows = CarLists.library(home).flatMap(\.rows)
        XCTAssertEqual(rows.map(\.action), [.browse(.album), .browse(.mix)], "what is empty is left out, and so are thousands of artists")
        XCTAssertEqual(rows.map(\.title), ["Albums", "DJ Mixes"])
        XCTAssertEqual(rows[1].detail, "455")
        XCTAssertEqual(rows[0].item(picture: nil) { _, _ in }.accessoryType, .disclosureIndicator)
        XCTAssertEqual(CarLists.library(Home()).flatMap(\.rows).count, 5, "before the first answer all of them are offered")
    }

    func testLettersAreTheDJs() {
        let expected = ["The Beatles": "B", "A Tribe Called Quest": "T", "An Evening": "E", "$O$": "O", "(What's the Story)": "W", "10,000 Days": "#",
                        "Ágætis byrjun": "A", "Ænima": "A", "Øresund": "O", "The The": "T", "A": "A", "The": "T", "...": "#", "": "#", "Кино": "K"]
        for (title, letter) in expected { XCTAssertEqual(CarLists.letter(of: title), letter, title) }
    }

    func testLongListsHaveLetters() {
        func item(_ title: String) -> Item { Item(kind: .album, key: title, title: title) }
        let few = ["Blue Hours", "Northbound"].map(item)
        XCTAssertEqual(CarLists.all(few, new: few).map(\.title), [nil], "a short list is just a list")
        XCTAssertTrue(CarLists.all([]).isEmpty)

        let many = (1...13).map { item("Album \($0)") } + (1...13).map { item("The Bright \($0)") } + [item("Zebra"), item("1999")]
        let s = CarLists.all(many, new: [item("Zebra")])
        XCTAssertEqual(s.map(\.title), ["Recently added", "A", "B", "Z", "#"])
        XCTAssertEqual(s.map(\.letter), [nil, "A", "B", "Z", "#"])
        XCTAssertEqual(s.dropFirst().flatMap(\.rows).map(\.title), many.map(\.title), "in the DJ's order, nothing lost")

        let tooMany = CarLists.all(many, new: [item("Zebra")], limit: 28)
        XCTAssertEqual(tooMany.map(\.title), ["Recently added", "A to Z"], "more than fit into a list in the car: only the letters")
        XCTAssertEqual(tooMany[1].rows.map(\.title), ["A", "B", "Z", "#"])
        XCTAssertEqual(tooMany[1].rows.map(\.detail), ["13", "13", "1", "1"])
        XCTAssertTrue(tooMany[1].rows.allSatisfy(\.opens))
        XCTAssertEqual(tooMany[1].rows.flatMap { row -> [Item] in if case .open(_, let part) = row.action { return part } else { return [] } }, many)
        for l in "abcdefghijklmnopqrstuvwxyz" { XCTAssertNotNil(UIImage(systemName: "\(l).circle.fill"), "\(l)") }
    }

    func testUpNext() {
        let queue = PlayQueue([Track(id: "a", title: "One"), Track(id: "b", title: "Two", artist: "Vector Nine", duration: 300, cover: "x"),
                               Track(id: "c", title: "Chapter 4", artist: "Read by Edwin Hale", duration: 1500, kind: .spoken, part: "Part 4 of 9"), Track(id: "d")])
        let s = CarLists.upNext(queue)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].title, "3 parts · 30 min")
        XCTAssertEqual(CarLists.upNext(PlayQueue([Track(id: "a"), Track(id: "b", duration: 300)])).first?.title, "1 song · 5 min")
        XCTAssertEqual(s[0].rows.map(\.title), ["Two", "Chapter 4", "…"])
        XCTAssertEqual(s[0].rows[1].detail, "Read by Edwin Hale · Part 4 of 9")
        XCTAssertEqual(s[0].rows.map(\.action), queue.upcoming.map { .jump($0.id) })
        XCTAssertTrue(CarLists.upNext(PlayQueue([Track(id: "a")])).isEmpty)
    }

    func testAListInTheCar() {
        let settings = Settings(defaults: UserDefaults(suiteName: "car-tests-" + UUID().uuidString)!, environment: ["CARDJ_TEST": "1"])
        let list = CarList("Albums", settings: settings) { _, done in done() }
        list.show([], note: "Nothing here yet")
        XCTAssertEqual(list.template.emptyViewTitleVariants, ["Nothing here yet"])
        list.show([CarSection(title: "A", letter: "A", rows: [CarLists.line(Item(kind: .album, key: "1", title: "Abbey Road"))]),
                   CarSection(title: "B", letter: "B", rows: [CarLists.line(Item(kind: .album, key: "2", title: "Blue Hours"))])])
        XCTAssertEqual(list.template.sections.map(\.header), ["A", "B"])
        XCTAssertEqual(list.template.sections.map(\.sectionIndexTitle), ["A", "B"])
        XCTAssertEqual(list.template.itemCount, 2)
        let before = list.template.sections.first?.items.first as? CPListItem
        list.show([CarSection(title: "A", letter: "A", rows: [CarLists.line(Item(kind: .album, key: "1", title: "Abbey Road"))]),
                   CarSection(title: "B", letter: "B", rows: [CarLists.line(Item(kind: .album, key: "2", title: "Blue Hours"))])])
        XCTAssertTrue(before != nil && before === list.template.sections.first?.items.first as? CPListItem, "the same again changes nothing in the car")
    }

    func testPictures() {
        XCTAssertEqual(CarPictures.tile("mic.fill", .brand).size.width, CPListItem.maximumImageSize.width)
        XCTAssertEqual(CarPictures.tile("no.such.symbol", .hue(0.99)).size.width, CPListItem.maximumImageSize.width, "an unknown symbol is no problem")
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 30)).image { _ in }
        XCTAssertEqual(CarPictures.cover(wide).size, CPListItem.maximumImageSize, "always square")
        for (name, p) in [("listening", CarPictures.listening), ("working", CarPictures.working), ("heart", CarPictures.heart)] {
            XCTAssertGreaterThan(p.images?.count ?? 0, 5, name)
            XCTAssertTrue((0.3...5).contains(p.duration), "\(name): CarPlay's limits")
            XCTAssertLessThanOrEqual(p.size.width, 150, name)
        }
    }

    /// Without this in Info.plist the app has an icon in the car, but nothing behind it.
    func testTheCarFindsTheApp() throws {
        let scenes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        let roles = try XCTUnwrap(scenes["UISceneConfigurations"] as? [String: Any])
        let car = try XCTUnwrap((roles[UISceneSession.Role.carTemplateApplication.rawValue] as? [[String: Any]])?.first)
        XCTAssertEqual(car["UISceneClassName"] as? String, "CPTemplateApplicationScene")
        let name = try XCTUnwrap(car["UISceneDelegateClassName"] as? String)
        XCTAssertTrue(NSClassFromString(name) is CPTemplateApplicationSceneDelegate.Type, name)
    }
}

/// What lies over the lists, with a scripted car.
@MainActor
final class CarOverlayTests: XCTestCase {
    /// Does what it is told as soon as the test says `go`.
    private final class Stage: CarStage {
        var calls: [String] = [], isCovered = false, refuses = false, isOnNowPlaying = false
        /// Somebody presses Cancel before the car has said that it is ready.
        var isClosedAtOnce = false
        private var open: [() -> Void] = []

        func leaveNowPlaying(done: @escaping @MainActor (Bool) -> Void) {
            guard isOnNowPlaying else { return done(false) }
            calls.append("leaves Now Playing")
            open.append {
                self.isOnNowPlaying = false
                done(true)
            }
        }

        func goToNowPlaying(done: @escaping @MainActor () -> Void) {
            calls.append("Now Playing")
            open.append {
                self.isOnNowPlaying = true
                done()
            }
        }

        func present(_ t: CPTemplate, animated: Bool, done: @escaping @MainActor (Bool) -> Void) {
            XCTAssertFalse(isOnNowPlaying, "iOS 16 ends the app")
            calls.append((t as? CPAlertTemplate)?.titleVariants.first ?? "?")
            open.append {
                if !self.refuses { self.isCovered = !self.isClosedAtOnce }
                done(!self.refuses)
            }
        }

        func dismiss(done: @escaping @MainActor () -> Void) {
            calls.append("away")
            open.append {
                self.isCovered = false
                done()
            }
        }

        func go() {
            while !open.isEmpty { open.removeFirst()() }
        }
    }

    private static func alert(_ name: String) -> CPAlertTemplate {
        CPAlertTemplate(titleVariants: [name], actions: [CPAlertAction(title: "OK", style: .default) { _ in }])
    }

    private let stage = Stage()
    private let greeting = CarOverlayTests.alert("greeting"), talk = CarOverlayTests.alert("talk")

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
        return done()
    }

    func testOneAfterTheOther() {
        let o = CarOverlay(stage)
        o.show(greeting)
        o.show(talk)
        XCTAssertEqual(stage.calls, ["greeting"], "CarPlay has to finish first")
        stage.go()
        XCTAssertEqual(stage.calls, ["greeting", "away", "talk"])
        XCTAssertTrue(o.shown === talk)
    }

    func testOnlyTheLastWishCounts() {
        let o = CarOverlay(stage)
        o.show(talk)
        o.show(nil)
        o.show(talk)
        stage.go()
        XCTAssertEqual(stage.calls, ["talk"], "it was only for a moment")
        o.show(nil)
        stage.go()
        XCTAssertNil(o.shown)
        XCTAssertFalse(stage.isCovered)
    }

    func testNowPlayingWaitsForItsTurn() {
        let o = CarOverlay(stage)
        o.show(talk)
        stage.go()
        o.show(nil)
        o.showNowPlaying()
        XCTAssertEqual(stage.calls, ["talk", "away"], "CarPlay can't change the lists before")
        stage.go()
        XCTAssertEqual(stage.calls, ["talk", "away", "Now Playing"])
        o.show(greeting)
        o.show(nil)
        stage.go()
        o.showNowPlaying()
        stage.go()
        XCTAssertTrue(stage.isOnNowPlaying)
        XCTAssertNil(o.shown)
    }

    /// iOS 16 ends the app when anything but a list covers "Now Playing".
    func testNowPlayingMakesRoom() {
        let o = CarOverlay(stage)
        stage.isOnNowPlaying = true
        o.show(talk)
        XCTAssertEqual(stage.calls, ["leaves Now Playing"], "first of all")
        stage.go()
        o.show(greeting)
        stage.go()
        XCTAssertEqual(stage.calls, ["leaves Now Playing", "talk", "away", "greeting"], "Now Playing doesn't come up between two of them")
        o.show(nil)
        stage.go()
        XCTAssertEqual(stage.calls.suffix(2), ["away", "Now Playing"], "and comes back at the end")

        o.show(talk)
        o.show(nil)
        stage.go()
        XCTAssertEqual(stage.calls.suffix(2), ["leaves Now Playing", "Now Playing"], "called off at once")
        o.show(talk)
        stage.go()
        stage.isCovered = false
        o.disappeared(talk)
        o.show(greeting)
        XCTAssertEqual(stage.calls.last, "Now Playing", "after Cancel, too")
        stage.go()
        XCTAssertEqual(stage.calls.suffix(2), ["leaves Now Playing", "greeting"], "what comes meanwhile waits until it is there")
    }

    func testCancelWasQuicker() {
        let o = CarOverlay(stage)
        var closed = 0
        o.onClosed = { _ in closed += 1 }
        stage.isClosedAtOnce = true
        o.show(talk)
        stage.go()
        XCTAssertEqual(closed, 1, "nobody goes on listening without a screen")
        XCTAssertNil(o.shown)
    }

    func testCancelInTheCar() {
        let o = CarOverlay(stage)
        var closed = 0
        o.onClosed = { [talk] in if $0 === talk { closed += 1 } }
        o.show(talk)
        stage.go()
        o.disappeared(talk)
        XCTAssertEqual(closed, 0, "it is still there: the car only looks at something else")
        stage.isCovered = false
        o.disappeared(talk)
        XCTAssertEqual(closed, 1)
        XCTAssertNil(o.shown)
        o.show(talk)
        stage.go()
        o.show(nil)
        o.disappeared(talk)
        stage.go()
        o.disappeared(talk)
        XCTAssertEqual(closed, 1, "closed from here: that is no Cancel")
        XCTAssertNil(o.shown)
    }

    func testTheCarRefuses() {
        let o = CarOverlay(stage)
        stage.refuses = true
        o.show(talk)
        stage.go()
        XCTAssertNil(o.shown)
        stage.refuses = false
        o.show(talk)
        stage.go()
        XCTAssertTrue(o.shown === talk, "the next time it works again")
    }

    func testTheCarDoesNotAnswer() async {
        let o = CarOverlay(stage, patience: 0.2)
        o.show(talk)
        o.show(nil)
        let gone = await wait(3) { stage.calls == ["talk", "away"] && o.shown == nil }
        XCTAssertTrue(gone, "never stuck: \(stage.calls)")
    }

    func testTheGreetingGoesByItself() async {
        let o = CarOverlay(stage)
        o.show(greeting, seconds: 0.2)
        stage.go()
        let gone = await wait(3) {
            stage.go()
            return !stage.isCovered
        }
        XCTAssertTrue(gone)
        XCTAssertEqual(stage.calls, ["greeting", "away"])
        // when something else has taken its place, that stays
        o.show(greeting, seconds: 0.2)
        o.show(talk)
        stage.go()
        let wrong = await wait(0.6) { !stage.isCovered }
        XCTAssertFalse(wrong)
        XCTAssertTrue(o.shown === talk)
    }

    func testVoiceScreen() {
        XCTAssertEqual(CarVoice(.listening).template.voiceControlStates.map(\.identifier), ["listening", "speaking", "working"])
        let v = CarVoice(.working)
        XCTAssertEqual(v.template.voiceControlStates.first?.identifier, "working", "it begins with what is going on")
        for s in v.template.voiceControlStates {
            XCTAssertFalse(s.titleVariants?.first?.isEmpty ?? true, s.identifier)
            XCTAssertNotNil(s.image, s.identifier)
        }
    }
}
