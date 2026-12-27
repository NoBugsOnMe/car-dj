import Foundation
import Network

/// Whether the PC at home can be reached, and over what. Checks when the app comes to the front, when the network
/// changes and after a failed call; while it can't be reached it looks again every ten seconds.
@MainActor
final class Connection: ObservableObject {
    enum State: Equatable {
        case unknown
        case online(Health)
        case offline(AppError)
    }

    @Published private(set) var state = State.unknown
    @Published private(set) var checking = false
    /// Cellular, or another phone's hotspot.
    @Published private(set) var metered = false

    var onReconnect: (() -> Void)?

    private let settings: Settings
    private let monitor = NWPathMonitor()
    private var hasNetwork = true
    private var retry: Task<Void, Never>?

    init(settings: Settings) {
        self.settings = settings
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status != .unsatisfied, metered = path.isExpensive
            Task { @MainActor in self?.pathChanged(up: up, metered: metered) }
        }
        monitor.start(queue: DispatchQueue(label: "cardj.network"))
    }

    var isOffline: Bool { if case .offline = state { return true } else { return false } }

    /// Version 2 of the service can take a request back when more is said after a pause.
    var takesBack: Bool { if case .online(let h) = state { return h.major >= 2 } else { return false } }

    var problem: AppError? { if case .offline(let e) = state { return e } else { return nil } }

    private func pathChanged(up: Bool, metered: Bool) {
        let back = up && !hasNetwork
        hasNetwork = up
        if self.metered != metered { self.metered = metered }
        if !up {
            set(.offline(.noNetwork))
        } else if back || isOffline {
            Task { await check() }
        }
    }

    /// Asks the DJ service whether it is there.
    @discardableResult
    func check() async -> Bool {
        guard settings.isConfigured else { return false }
        checking = true
        defer { checking = false }
        do {
            set(.online(try await DJClient(settings: settings).health()))
            return true
        } catch {
            set(.offline(AppError.from(error)))
            return false
        }
    }

    /// A call failed: find out whether that was the connection.
    func report(_ error: AppError) {
        if error.isConnection { set(.offline(error)) }
    }

    private func set(_ new: State) {
        let wasOffline = isOffline
        if state != new { state = new }
        if isOffline {
            guard retry == nil else { return }
            retry = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    guard let self, !Task.isCancelled, self.isOffline else { return }
                    await self.check()
                }
            }
        } else {
            retry?.cancel()
            retry = nil
            if wasOffline { onReconnect?() }
        }
    }
}
