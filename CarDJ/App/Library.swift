import Foundation

/// What the library screen shows: the DJ's home page (kept on the phone, so it is there at once), and whether the service
/// can browse at all.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var home: Home
    @Published private(set) var loading = false
    @Published private(set) var problem: AppError?
    /// The biggest genres, and how many there are.
    @Published private(set) var styles: Page?
    /// False with version 1 of the service, which has no library calls: that part of the screen is left out.
    @Published private(set) var supported = true

    let settings: Settings
    private let connection: Connection

    init(settings: Settings, connection: Connection) {
        self.settings = settings
        self.connection = connection
        if AppEnvironment.overrides["CARDJ_RESET"] == "1" { try? FileManager.default.removeItem(at: Self.file) }
        home = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(Home.self, from: $0) } ?? Home()
    }

    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(AppEnvironment.isTest ? "home-test.json" : "home.json")

    var client: DJClient { DJClient(settings: settings) }

    func refresh() async {
        guard settings.isConfigured, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let h = try await client.home()
            supported = true
            problem = nil
            if h != home {
                home = h
                if let data = try? JSONEncoder().encode(h) { try? data.write(to: Self.file, options: .atomic) }
            }
            if styles == nil { styles = try? await client.browse(.genre, limit: 24) }
        } catch {
            let e = AppError.from(error)
            if e == .unsupported {
                supported = false
                home = Home()
            } else {
                problem = e
                connection.report(e)
            }
        }
    }

    /// Requests to repeat: the DJ's list, or what this phone remembers.
    var recent: [Recent] {
        home.recent.isEmpty ? settings.history.map { Recent(text: $0) } : home.recent
    }

    /// Big buttons for a service (or a moment) without suggestions.
    var picks: [Pick] {
        home.picks.isEmpty ? [
            Pick(title: "Surprise me", symbol: "sparkles", text: "shuffle everything"),
            Pick(title: "Something chill", symbol: "leaf.fill", text: "something chill for the drive"),
            Pick(title: "Upbeat", symbol: "bolt.fill", text: "something upbeat for the highway"),
            Pick(title: "Deep cuts", symbol: "square.stack.3d.down.right.fill", text: "play some deep cuts"),
        ] : home.picks
    }
}
