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

@discardableResult
func simctl(_ arguments: String...) -> String { run("/usr/bin/xcrun", ["simctl"] + arguments) }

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

func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }

/// Everything that can be read on the car's display now. With a name the picture is kept.
func look(_ name: String? = nil) -> [Words] {
    let file = name.map { "\(folder)/car-\($0).png" } ?? NSTemporaryDirectory() + "car-now.png"
    simctl("io", udid, "screenshot", "--display=external", file)
    guard let image = NSImage(contentsOfFile: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
    display = CGSize(width: image.width, height: image.height)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: image).perform([request])
    let all = (request.results ?? []).compactMap { r -> Words? in
        guard let text = r.topCandidates(1).first?.string else { return nil }
        let b = r.boundingBox
        return Words(text: text, box: CGRect(x: b.minX * display.width, y: (1 - b.maxY) * display.height, width: b.width * display.width, height: b.height * display.height))
    }
    if let name { print("        \(name): \(all.map(\.text).joined(separator: " | "))") }
    return all
}

func find(_ text: String, in all: [Words]) -> Words? {
    all.first { plain($0.text) == plain(text) } ?? all.first { plain($0.text).contains(plain(text)) }
}

/// Waits until it can be read on the display.
@discardableResult
func see(_ text: String, _ seconds: Double = 15, photo: String? = nil) -> Words? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if let w = find(text, in: look()) {
            check(true, "“\(text)” is there")
            if let photo { _ = look(photo) }
            return w
        }
    } while Date() < end
    check(false, "“\(text)” is there")
    _ = look("missing-" + plain(text))
    return nil
}

func gone(_ text: String, _ seconds: Double = 15) {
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

/// Touches the display at this pixel.
func touch(_ x: Double, _ y: Double) {
    let n = simulator("perform action \"AXRaise\" of \(carWindow)", "get {position, size} of \(carWindow)")
        .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard n.count == 4 else { return check(false, "the car's window: \(n)") }
    let scale = n[2] / display.width, title = n[3] - display.height * scale
    let at = CGPoint(x: n[0] + x * scale, y: n[1] + title + y * scale)
    for (type, wait) in [(CGEventType.mouseMoved, 0.1), (.leftMouseDown, 0.12), (.leftMouseUp, 0.4)] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        pause(wait)
    }
}

func tap(_ text: String, _ seconds: Double = 15) {
    guard let w = see(text, seconds) else { return }
    touch(w.box.midX, w.box.midY)
}

// MARK: the drive

let greeting = "for the best passenger there is"            // from mock/test-on.sh

// into a corner: in the middle macOS may put questions of its own on top
simulator("set position of \(carWindow) to {8, 40}")
mock(#"{"ahead": "wait", "many": true, "off": false}"#)
_ = look("00-home")
tap("Car DJ", 60)
for i in 1...5 { _ = look("01-start-\(i)") }
see(greeting, 15, photo: "01-greeting")
gone(greeting, 20)
see("Quick picks", 20)
pause(1)
_ = look("02-for-you")

print("-- Cancel on the voice screen: the DJ never hears of it")
tap("Talk")
see("What would you like to hear", 10, photo: "03-listening")
tap("Cancel", 5)
gone("What would you like to hear", 8)
pause(4)
check(log("/v1/command").isEmpty, "called off")
_ = look("04-called-off")

print("-- a request: the scripted microphone hears something after 2.5 seconds, for 3 seconds")
tap("Talk")
see("I'm listening", 12, photo: "05-speaking")
see("One moment", 15, photo: "06-working")
gone("One moment", 25)
pause(4)
_ = look("07-now-playing")
check(log("/v1/command").count == 2, "sent at the pause, and when it was clear that this was all")
check(!log("/v1/played").isEmpty, "a song plays")

print("exit code \(failures == 0 ? 0 : 1), \(failures) failed")
exit(failures == 0 ? 0 : 1)
