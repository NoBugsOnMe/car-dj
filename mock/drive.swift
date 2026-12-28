// Drives through Car DJ's screens on a simulated car's display and photographs them:  drive <udid> <folder for the pictures>
//
// It works like somebody in the car: it reads what is on the display and clicks on it, in the Simulator's window. (Xcode's own UI
// tests can't do this: they never begin while a CarPlay display is connected.) The display is switched on by mock/carplay.sh, the app
// gets the addresses of mock/server.py from a file (mock/test-on.sh), and the car starts it.
import AppKit
import Vision

setvbuf(stdout, nil, _IOLBF, 0)
let udid = CommandLine.arguments[1], folder = CommandLine.arguments[2]
var failures = 0
var display = CGSize(width: 800, height: 480)

// MARK: tools

@discardableResult
func run(_ tool: String, _ arguments: [String], seconds: Double = 40) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { p.terminate() } }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Something in the Simulator app's own windows and menus.
@discardableResult
func simulator(_ lines: String...) -> String {
    run("/usr/bin/osascript", (["tell application \"System Events\" to tell process \"Simulator\"", "set frontmost to true"] + lines + ["end tell"]).flatMap { ["-e", $0] })
}

let carWindow = "(first window whose name contains \"CarPlay\")"

func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok    " : "FAILED")  \(what)")
    if !ok { failures += 1 }
}

// MARK: the mock server

func fetch(_ path: String, post json: String? = nil) -> Data? {
    var r = URLRequest(url: URL(string: "http://127.0.0.1:8095" + path)!)
    if let json {
        r.httpMethod = "POST"
        r.httpBody = Data(json.utf8)
    }
    var out: Data?
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: r) { data, _, _ in
        out = data
        done.signal()
    }.resume()
    _ = done.wait(timeout: .now() + 15)
    return out
}

/// What the mock DJ does from now on. Empties its log, too.
func mock(_ json: String) { check(fetch("/mock", post: json) != nil, "the mock server takes \(json)") }

/// What the app has sent to the DJ.
func log(_ path: String) -> [[String: Any]] {
    guard let data = fetch("/log"), let all = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    return all.filter { $0["path"] as? String == path }.compactMap { $0["body"] as? [String: Any] }
}

// MARK: eyes

struct Words {
    var text: String
    /// Pixels of the display, from its top left corner.
    var box: CGRect
}

func plain(_ s: String) -> String { String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })) }

func photo(_ name: String) -> String {
    let file = "\(folder)/car-\(name).png"
    run("/usr/bin/xcrun", ["simctl", "io", udid, "screenshot", "--display=external", file])
    return file
}

func read(_ file: String) -> [Words] {
    guard let image = NSImage(contentsOfFile: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
    display = CGSize(width: image.width, height: image.height)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { r -> Words? in
        guard let text = r.topCandidates(1).first?.string else { return nil }
        let b = r.boundingBox
        return Words(text: text, box: CGRect(x: b.minX * display.width, y: (1 - b.maxY) * display.height, width: b.width * display.width, height: b.height * display.height))
    }
}

/// Everything that can be read on the car's display now. With a name the picture is kept.
func look(_ name: String? = nil) -> [Words] {
    let file = photo(name ?? "now"), all = read(file)
    if let name { print("        \(name): \(all.map(\.text).joined(separator: " | "))") } else { try? FileManager.default.removeItem(atPath: file) }
    return all
}

/// Pictures as fast as they come, for what is only there for a moment; they are read afterwards.
func series(_ name: String, _ count: Int) -> [[Words]] {
    let began = Date()
    let files = (1...count).map { i in (photo(String(format: "%@-%02d", name, i)), Date().timeIntervalSince(began)) }
    return files.enumerated().map { i, f in
        let all = read(f.0)
        print(String(format: "        %@-%02d, %.1f s: ", name, i + 1, f.1) + all.map(\.text).joined(separator: " | "))
        return all
    }
}

func find(_ text: String, in all: [Words]) -> Words? {
    all.first { plain($0.text) == plain(text) } ?? all.first { plain($0.text).contains(plain(text)) }
}

func check(_ text: String, in many: [[Words]]) { check(many.contains { find(text, in: $0) != nil }, "“\(text)” is there") }

/// Waits until it can be read on the display.
@discardableResult
func see(_ text: String, _ seconds: Double = 20, photo name: String? = nil) -> Words? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if let w = find(text, in: look()) {
            check(true, "“\(text)” is there")
            if let name { _ = look(name) }
            return w
        }
    } while Date() < end
    check(false, "“\(text)” is there")
    _ = look("missing-" + plain(text))
    return nil
}

func gone(_ text: String, _ seconds: Double = 20) {
    let end = Date().addingTimeInterval(seconds)
    while find(text, in: look()) != nil {
        if Date() > end { return check(false, "“\(text)” goes away") }
    }
    check(true, "“\(text)” goes away")
}

func until(_ seconds: Double, _ what: String, _ done: () -> Bool) {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > end { return check(false, what) }
        pause(0.3)
    }
    check(true, what)
}

// MARK: fingers

/// macOS may allow clicks only to its own script runner.
var byScript = !CGPreflightPostEventAccess()

/// Touches the display at this pixel.
func touch(_ x: Double, _ y: Double) {
    let n = simulator("perform action \"AXRaise\" of \(carWindow)", "get {position, size} of \(carWindow)")
        .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard n.count == 4 else { return check(false, "the car's window: \(n)") }
    let scale = n[2] / display.width, title = n[3] - display.height * scale
    let at = CGPoint(x: n[0] + x * scale, y: n[1] + title + y * scale)
    print("        touches \(Int(x)), \(Int(y)): on the desktop \(Int(at.x)), \(Int(at.y))\(byScript ? ", by script" : "")")
    if byScript {
        run("/usr/bin/osascript", ["-l", "JavaScript", "-e", "ObjC.import('CoreGraphics'); const p = $.CGPointMake(\(at.x), \(at.y)); "
            + "for (const t of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) { "
            + "$.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent($(), t, p, $.kCGMouseButtonLeft)); delay(0.12) }"])
        return
    }
    let steps: [(CGEventType, Double)] = [(.mouseMoved, 0.1), (.leftMouseDown, 0.12), (.leftMouseUp, 0.1)]
    for (type, wait) in steps {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        pause(wait)
    }
}

@discardableResult
func tap(_ text: String, _ seconds: Double = 20) -> Bool {
    guard let w = see(text, seconds) else { return false }
    touch(w.box.midX, w.box.midY)
    return true
}

/// The phone's own display.
func phone(_ name: String) { run("/usr/bin/xcrun", ["simctl", "io", udid, "screenshot", "--display=internal", "\(folder)/phone-\(name).png"]) }

func phoneMenu(_ entry: String) { simulator("click menu item \"\(entry)\" of menu 1 of menu bar item \"Device\" of menu bar 1") }

// MARK: the drive

let greeting = "for the best passenger there is"            // from mock/test-on.sh

/// Below the song, on a display of this size.
func touchMicrophone() { touch(385, 430) }

/// On the listening screen. Reading the display first would take a slow Mac longer than the DJ needs for its answer; and where Cancel
/// was, there is "Back" then.
func cancel() {
    pause(3)
    touch(189, 46)
}

/// Touches the app's icon until the greeting or the start page is there. (A Mac that is still busy with itself may lose a touch, or
/// take so long to start the app that iOS gives up.)
func open() -> Bool {
    // into a corner: in the middle macOS may put questions of its own on top
    simulator("set position of \(carWindow) to {8, 40}")
    // after it has been connected it takes the display a minute or two to show something
    guard let icon = see("Car DJ", 420) else { return false }
    pause(5)
    _ = look("00-home")
    for _ in 1...4 {
        touch(icon.box.midX, icon.box.midY - 90)
        let began = Date()
        pause(4)
        while Date().timeIntervalSince(began) < 70 {
            let now = look()
            if find(greeting, in: now) != nil || find("Say what you want", in: now) != nil { return true }
            if find("Messages", in: now) != nil, Date().timeIntervalSince(began) > 12 { break }
        }
        byScript.toggle()
    }
    return false
}

func externalDisplay(_ entry: String) {
    simulator("click menu item \"\(entry)\" of menu 1 of menu item \"External Displays\" of menu 1 of menu bar item \"I/O\" of menu bar 1")
    pause(10)
}

mock(#"{"ahead": "wait", "many": true, "off": false}"#)
var opened = open()
if !opened {
    print("        the touches don't arrive: once more with the display connected anew")
    externalDisplay("Disabled")
    externalDisplay("CarPlay")
    opened = open()
}
check(opened, "a touch on the icon opens the app")
guard opened else { exit(1) }           // some of GitHub's Macs swallow them all
see(greeting, 60, photo: "01-greeting")
gone(greeting, 40)
see("Continue listening", photo: "02-for-you")
touch(757, 370)
pause(2)
_ = look("03-for-you-below")
touch(757, 200)
pause(2)

print("-- Cancel on the listening screen")
mock(#"{"ahead": "slow"}"#)          // with a DJ that takes its time, so that there is time to press it
if tap("Talk") { cancel() }
see("Continue listening")
pause(8)
// when it comes after the first pause, the recording is on its way already: then it is taken back
check(log("/v1/played").isEmpty, "called off: nothing plays")
check(log("/v1/command").isEmpty || !log("/v1/forget").isEmpty, "the DJ hears nothing of it, or that it doesn't count (\(log("/v1/command").count) sent)")
mock(#"{"ahead": "wait"}"#)

print("-- a request: the scripted microphone hears something after 2.5 seconds, for 3 seconds")
if tap("Talk") {
    let said = series("04-talk", 6)
    // the first words are only there for two and a half seconds
    check(said.contains { find("What would you like to hear", in: $0) != nil || find("I'm listening", in: $0) != nil }, "the listening screen is there")
}
until(40, "a song plays") { !log("/v1/played").isEmpty }
check(log("/v1/command").count == 2, "sent at the pause, and when it was clear that this was all (\(log("/v1/command").count) times)")
see("Up next")
// some of GitHub's Macs have no sound: then the song doesn't get anywhere, and CarPlay doesn't show it
pause(6)
let sounds = look("05-now-playing").count > 5
print("        \(sounds ? "with sound" : "this Mac has no sound")")

print("-- the microphone on Now Playing, and Cancel there: iOS 16 ends an app that covers it")
mock(#"{"ahead": "slow"}"#)
touchMicrophone()
cancel()
see("Up next", photo: "06-now-playing-is-back")

print("-- what comes next")
if tap("Up next") {
    pause(3)
    _ = look("07-up-next")
    touch(755, 44)          // the microphone in the corner
    cancel()
    pause(3)
    _ = look("07-up-next-again")
    let begun = log("/v1/played").count
    touch(440, 230)
    until(20, "another song") { log("/v1/played").count > begun }
    see("Up next", photo: "08-another-song")
}

print("-- the library")
tap("Back")
pause(3)
_ = look("09-for-you-with-music")
if sounds {             // then CarPlay has a button of its own for what is playing
    touch(755, 44)
    if see("Up next", 10, photo: "09-from-the-list") != nil {
        touchMicrophone()
        cancel()
        see("Up next")
        tap("Back")
    }
}
tap("Library")
see("DJ Mixes", photo: "09-library")
tap("Albums")
pause(6)
_ = look("10-albums")
touch(757, 370)
pause(3)
_ = look("11-albums-below")
touch(440, 230)
until(30, "an album is asked for") { log("/v1/play").last?["kind"] as? String == "album" }
see("Up next", photo: "12-album-playing")

print("-- the phone is locked, as in a pocket")
phoneMenu("Lock")
pause(4)
phone("locked")
mock(#"{"ahead": "answer"}"#)
touchMicrophone()
_ = series("13-phone-locked", 4)
until(30, "a locked phone doesn't end the conversation") { !log("/v1/command").isEmpty }
see("Up next", 30, photo: "14-answered")

print("-- home is out of reach")
mock(#"{"off": true}"#)
touchMicrophone()
see("Can't reach your PC", 60, photo: "15-no-connection")
gone("Can't reach your PC")
tap("Back")
tap("Back", 6)
_ = look("16-afterwards")

print("\(failures) failed")
exit(failures == 0 ? 0 : 1)
