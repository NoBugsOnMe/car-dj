import Foundation

/// What can go wrong, in words that help.
enum AppError: LocalizedError, Equatable {
    case notConfigured
    /// The phone itself has no connection.
    case noNetwork
    /// The phone is online, the PC at home doesn't answer.
    case homeUnreachable
    case wrongToken
    case wrongLogin
    /// The service doesn't know this call: an older version.
    case unsupported
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Set up the connection to your PC first (Library, then the gear)."
        case .noNetwork: return "The phone has no internet connection."
        case .homeUnreachable: return "Can't reach your PC at home. Is WireGuard on, and the PC awake?"
        case .wrongToken: return "The DJ doesn't accept the token. Check it in Settings."
        case .wrongLogin: return "Navidrome doesn't accept the user name or password. Check them in Settings."
        case .unsupported: return "The DJ on your PC is an older version that can't do this yet."
        case .server(let message): return message
        }
    }

    /// Worth trying again by itself.
    var isConnection: Bool { self == .noNetwork || self == .homeUnreachable }

    static func from(_ error: Error) -> AppError {
        if let e = error as? AppError { return e }
        guard let e = error as? URLError else { return .server(error.localizedDescription) }
        switch e.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .noNetwork
        case .badURL, .unsupportedURL: return .server("The address in Settings isn't valid.")
        default: return .homeUnreachable
        }
    }
}
