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

// MARK: the drive

let greeting = "for the best passenger there is"            // from mock/test-on.sh

print("may click: \(CGPreflightPostEventAccess())")
// into a corner: in the middle macOS may put questions of its own on top
simulator("set position of \(carWindow) to {8, 40}")
mock(#"{"ahead": "wait", "many": true, "off": false}"#)

guard let icon = see("Car DJ", 420) else { exit(1) }
pause(5)
_ = look("00-home")
var start: [[Words]] = []
for _ in 1...2 {
    touch(icon.box.midX, icon.box.midY - 90)
    start = series("01-start", 20)
    if find("Messages", in: start.last ?? []) == nil { break }
    byScript.toggle()           // the touch didn't arrive
}
check(greeting, in: start)
see("Talk", 60)
gone(greeting)
pause(2)
_ = look("02-for-you")

print("-- Cancel on the voice screen: the DJ never hears of it")
tap("Talk")
if let cancel = see("Cancel", 8) { touch(cancel.box.midX, cancel.box.midY) }
_ = look("03-after-cancel")
pause(6)
check(log("/v1/command").isEmpty, "called off")
_ = look("04-called-off")

print("-- a request: the scripted microphone hears something after 2.5 seconds, for 3 seconds")
if tap("Talk") {
    let said = series("05-talk", 14)
    check("What would you like to hear", in: said)
    check("I'm listening", in: said)
    check("One moment", in: said)
}
until(30, "a song plays") { !log("/v1/played").isEmpty }
check(log("/v1/command").count == 2, "sent at the pause, and when it was clear that this was all (\(log("/v1/command").count) times)")
pause(3)
_ = look("06-now-playing")

print("-- what comes next")
if tap("Up next") {
    pause(3)
    _ = look("07-up-next")
    let begun = log("/v1/played").count
    touch(440, 230)
    until(20, "another song") { log("/v1/played").count > begun }
    pause(2)
    _ = look("08-another-song")
}

print("\(failures) failed")
exit(failures == 0 ? 0 : 1)
