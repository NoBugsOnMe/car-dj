import Foundation
import Security

/// Server addresses and preferences (UserDefaults); the password and the DJ token live in the Keychain.
final class Settings: ObservableObject {
    static let shared = Settings()

    enum Speak: String, CaseIterable { case everything, mixes, off }
    enum Pause: String, CaseIterable { case short, normal, long }
    enum KeepAwake: String, CaseIterable { case off, charging, always }

    private let d: UserDefaults
    private let keychain: Bool

    // connection
    @Published var navidromeURL: String { didSet { d.set(navidromeURL, forKey: "navidromeURL") } }
    @Published var djURL: String { didSet { d.set(djURL, forKey: "djURL") } }
    @Published var username: String { didSet { d.set(username, forKey: "username") } }
    @Published var password: String { didSet { if keychain { Keychain.set(password, for: "password") } } }
    @Published var djToken: String { didSet { if keychain { Keychain.set(djToken, for: "djToken") } } }

    // listening
    @Published var autoStop: Bool { didSet { d.set(autoStop, forKey: "autoStop") } }
    @Published var pause: Pause { didSet { d.set(pause.rawValue, forKey: "pause") } }
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }

    // the DJ's voice
    @Published var speak: Speak { didSet { d.set(speak.rawValue, forKey: "speak") } }
    /// A voice id on the PC ("af_heart"), or "iphone" for the phone's own speech.
    @Published var djVoice: String { didSet { d.set(djVoice, forKey: "djVoice") } }

    // playback
    @Published var evenLoudness: Bool { didSet { d.set(evenLoudness, forKey: "evenLoudness") } }
    @Published var skipSilence: Bool { didSet { d.set(skipSilence, forKey: "skipSilence") } }
    /// Over Bluetooth the microphone stays ready between requests (see AudioSession).
    @Published var keepMicReady: Bool { didSet { d.set(keepMicReady, forKey: "keepMicReady") } }
    @Published var cellularQuality: Int { didSet { d.set(cellularQuality, forKey: "cellularQuality") } }
    @Published var cacheAhead: Int { didSet { d.set(cacheAhead, forKey: "cacheAhead") } }
    @Published var cacheLimitGB: Int { didSet { d.set(cacheLimitGB, forKey: "cacheLimitGB") } }
    @Published var spokenSpeed: Double { didSet { d.set(spokenSpeed, forKey: "spokenSpeed") } }

    // car
    @Published var keepAwake: KeepAwake { didSet { d.set(keepAwake.rawValue, forKey: "keepAwake") } }
    @Published var playWhenCarConnects: Bool { didSet { d.set(playWhenCarConnects, forKey: "playWhenCarConnects") } }
    @Published var wheelTalk: Bool { didSet { d.set(wheelTalk, forKey: "wheelTalk") } }
    /// Heart and "never again" on the lock screen (iOS may show them where Previous was).
    @Published var lockScreenHeart: Bool { didSet { d.set(lockScreenHeart, forKey: "lockScreenHeart") } }
    /// Shown for a moment when the app opens on a CarPlay screen; empty: nothing.
    @Published var carGreeting: String { didSet { d.set(carGreeting, forKey: "carGreeting") } }

    /// The listener's own buttons, in their order.
    @Published var presets: [Pick] {
        didSet { d.set(try? JSONEncoder().encode(presets), forKey: "presets") }
    }
    /// Requests made on this phone, newest first (shown until the PC sends its own list, and when it can't).
    @Published var history: [String] { didSet { d.set(history, forKey: "history") } }
    @Published var seenVersion: String { didSet { d.set(seenVersion, forKey: "seenVersion") } }

    /// One DJ session per phone, so follow-ups ("more upbeat") apply to this phone's mix.
    let sessionID: String

    init(defaults: UserDefaults = AppEnvironment.defaults, environment: [String: String] = AppEnvironment.overrides) {
        let d = defaults
        self.d = d
        keychain = environment.isEmpty
        navidromeURL = environment["CARDJ_ND_URL"] ?? d.string(forKey: "navidromeURL") ?? ""
        djURL = environment["CARDJ_DJ_URL"] ?? d.string(forKey: "djURL") ?? ""
        username = environment["CARDJ_USER"] ?? d.string(forKey: "username") ?? ""
        password = environment["CARDJ_PASSWORD"] ?? (environment.isEmpty ? Keychain.get("password") : nil) ?? ""
        djToken = environment["CARDJ_TOKEN"] ?? (environment.isEmpty ? Keychain.get("djToken") : nil) ?? ""

        autoStop = d.object(forKey: "autoStop") as? Bool ?? true
        pause = Pause(rawValue: d.string(forKey: "pause") ?? "") ?? .normal
        sounds = d.object(forKey: "sounds") as? Bool ?? true
        haptics = d.object(forKey: "haptics") as? Bool ?? true

        // version 1 had one switch, "announce"
        let announced = d.object(forKey: "announce") as? Bool ?? true
        speak = Speak(rawValue: d.string(forKey: "speak") ?? "") ?? (announced ? .everything : .off)
        djVoice = d.string(forKey: "djVoice") ?? "af_heart"

        evenLoudness = d.object(forKey: "evenLoudness") as? Bool ?? true
        skipSilence = d.object(forKey: "skipSilence") as? Bool ?? true
        keepMicReady = d.object(forKey: "keepMicReady") as? Bool ?? true
        cellularQuality = d.object(forKey: "cellularQuality") as? Int ?? 256
        cacheAhead = d.object(forKey: "cacheAhead") as? Int ?? 3
        cacheLimitGB = d.object(forKey: "cacheLimitGB") as? Int ?? 2
        spokenSpeed = d.object(forKey: "spokenSpeed") as? Double ?? 1

        keepAwake = KeepAwake(rawValue: d.string(forKey: "keepAwake") ?? "") ?? .charging
        playWhenCarConnects = d.bool(forKey: "playWhenCarConnects")
        wheelTalk = d.bool(forKey: "wheelTalk")
        lockScreenHeart = d.bool(forKey: "lockScreenHeart")
        carGreeting = environment["CARDJ_CAR_GREETING"] ?? d.string(forKey: "carGreeting") ?? ""

        presets = d.data(forKey: "presets").flatMap { try? JSONDecoder().decode([Pick].self, from: $0) } ?? []
        history = d.stringArray(forKey: "history") ?? []
        seenVersion = d.string(forKey: "seenVersion") ?? ""

        if let s = d.string(forKey: "sessionID") {
            sessionID = s
        } else {
            sessionID = "iphone-" + UUID().uuidString.prefix(8).lowercased()
            d.set(sessionID, forKey: "sessionID")
        }
    }

    var isConfigured: Bool {
        !navidromeURL.isEmpty && !djURL.isEmpty && !username.isEmpty && !password.isEmpty && !djToken.isEmpty
    }

    /// "my-pc:8095/" -> "http://my-pc:8095"
    static func address(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty || s.contains("://") ? s : "http://" + s
    }

    func remember(request: String) {
        let t = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > 1 else { return }
        history = Array(([t] + history.filter { $0.caseInsensitiveCompare(t) != .orderedSame }).prefix(20))
    }

    func isPinned(_ text: String) -> Bool { presets.contains { $0.text == text } }

    func togglePin(_ pick: Pick) {
        if isPinned(pick.text) {
            presets.removeAll { $0.text == pick.text }
        } else {
            presets.append(pick)
        }
    }
}

/// How the UI tests start the app: addresses of the mock server, a scripted microphone, clean settings.
enum AppEnvironment {
    #if DEBUG
    /// Given by the test that starts the app. When the car starts it (CarPlay), nobody can give it anything: then from a file.
    static let overrides: [String: String] = {
        let given = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("CARDJ_") }
        let file = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("overrides.json")
        guard given.isEmpty, let data = try? Data(contentsOf: file) else { return given }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()
    #else
    static let overrides: [String: String] = [:]
    #endif

    static var isTest: Bool { !overrides.isEmpty }

    /// Seconds between two pictures of an animation. The test machines draw without a graphics chip.
    static func frame(_ perSecond: Double) -> Double { 1 / (isTest ? min(8, perSecond) : perSecond) }

    static let defaults: UserDefaults = {
        guard isTest, let d = UserDefaults(suiteName: "cardj.uitest") else { return .standard }
        if overrides["CARDJ_RESET"] == "1" { d.removePersistentDomain(forName: "cardj.uitest") }
        return d
    }()

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }
}

enum Keychain {
    private static let service = "CarDJ"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock   // readable while locked in the car
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
