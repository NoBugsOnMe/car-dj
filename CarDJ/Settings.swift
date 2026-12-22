import Foundation
import Security

/// Server addresses and preferences (UserDefaults); the password and the DJ token live in the Keychain.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var navidromeURL: String { didSet { d.set(navidromeURL, forKey: "navidromeURL") } }
    @Published var djURL: String { didSet { d.set(djURL, forKey: "djURL") } }
    @Published var username: String { didSet { d.set(username, forKey: "username") } }
    @Published var announce: Bool { didSet { d.set(announce, forKey: "announce") } }
    @Published var cacheAhead: Int { didSet { d.set(cacheAhead, forKey: "cacheAhead") } }
    /// A Kokoro voice id on the PC ("af_heart"), or "iphone" for the phone's own speech.
    @Published var djVoice: String { didSet { d.set(djVoice, forKey: "djVoice") } }
    /// EQ gains in dB (-9...9), applied live.
    @Published var eq: Equalizer.Gains {
        didSet {
            d.set([eq.bass, eq.mid, eq.treble], forKey: "eq")
            Equalizer.shared.set(eq)
        }
    }
    @Published var password: String { didSet { Keychain.set(password, for: "password") } }
    @Published var djToken: String { didSet { Keychain.set(djToken, for: "djToken") } }

    /// One DJ session per phone, so follow-ups ("more upbeat") apply to this phone's mix.
    let sessionID: String

    private init() {
        navidromeURL = d.string(forKey: "navidromeURL") ?? ""
        djURL = d.string(forKey: "djURL") ?? ""
        username = d.string(forKey: "username") ?? ""
        announce = d.object(forKey: "announce") as? Bool ?? true
        cacheAhead = d.object(forKey: "cacheAhead") as? Int ?? 3
        djVoice = d.string(forKey: "djVoice") ?? "af_heart"
        let g = d.array(forKey: "eq") as? [Float] ?? [0, 0, 0]
        let gains = g.count == 3 ? Equalizer.Gains(bass: g[0], mid: g[1], treble: g[2]) : Equalizer.Gains()
        eq = gains
        Equalizer.shared.set(gains)
        password = Keychain.get("password") ?? ""
        djToken = Keychain.get("djToken") ?? ""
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
