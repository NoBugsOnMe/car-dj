import AVFoundation
import UIKit

/// One audio session for playing and recording: music goes to the car over Bluetooth (A2DP), requests are recorded with
/// the phone's own microphone (no hands-free profile, so the music keeps its quality). Also watches what the outside
/// world does to the sound: calls, navigation prompts, the car coming and going.
@MainActor
final class AudioSession {
    enum Event {
        case interrupted
        /// `resume`: iOS suggests going on.
        case interruptionEnded(resume: Bool)
        /// The car or headphones are gone: never go on over the phone's speaker.
        case outputLost
        /// A car or another Bluetooth output appeared.
        case outputFound
        /// iOS restarted its audio system: players and recorders have to be made again.
        case reset
    }

    var onEvent: ((Event) -> Void)?
    private(set) var problem: String?

    init() {
        configure()
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init)
            let resume = options?.contains(.shouldResume) ?? false
            Task { @MainActor in
                if type == .began { self?.onEvent?(.interrupted) }
                if type == .ended { self?.onEvent?(.interruptionEnded(resume: resume)) }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            Task { @MainActor in
                switch reason {
                case .oldDeviceUnavailable: self?.onEvent?(.outputLost)
                case .newDeviceAvailable: if AudioSession.isWireless { self?.onEvent?(.outputFound) }
                default: break
                }
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.configure()
                self?.onEvent?(.reset)
            }
        }
    }

    func configure() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
            try s.setActive(true)
            problem = nil
        } catch {
            problem = "The phone's audio isn't available: \(error.localizedDescription)"
        }
    }

    /// After a call or Siri the session may be off.
    func activate() { try? AVAudioSession.sharedInstance().setActive(true) }

    static var isWireless: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothA2DP, .carAudio, .bluetoothLE, .airPlay].contains($0.portType) }
    }

    /// "Model 3", "AirPods", ...; nil for the phone's own speaker.
    static var outputName: String? {
        guard let o = AVAudioSession.sharedInstance().currentRoute.outputs.first,
              ![.builtInSpeaker, .builtInReceiver].contains(o.portType) else { return nil }
        return o.portName
    }
}
