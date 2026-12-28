import AVFoundation
import UIKit

/// What the microphone needs from the audio session.
@MainActor
protocol MicrophoneSession: AnyObject {
    /// Recording is possible right now, without changing anything.
    var isReady: Bool { get }
    /// The microphone is about to open.
    func listen() throws
    /// It has closed: back to the best sound, before any music gets louder.
    func rest()
}

/// Music goes over the car's music channel, requests are recorded with the phone's own microphone.
///
/// iOS has one "category" for the whole app. Recording needs `.playAndRecord`, but in that category a car with CarPlay plays
/// everything over its voice channel: mono and dull, like a phone call. So the category is only changed while somebody is
/// listening, and at rest it is `.playback`. The exception is Bluetooth's music channel (A2DP), which sounds the same either
/// way: there the microphone may stay ready, which saves a moment at every request.
///
/// It also watches what the outside world does to the sound: calls, navigation prompts, the car coming and going.
@MainActor
final class AudioSession: MicrophoneSession {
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
    /// The category was changed. AVFoundation may have paused the music because of that.
    var onSwitch: (() -> Void)?
    /// How long the last `rest` took, in milliseconds.
    private(set) var restTook = 0

    private let settings: Settings
    private var listening = false
    private var switchedAt = -100.0
    /// Where the music came out the last time everything was quiet.
    private var settled: AVAudioSession.Port?
    private var look: Task<Void, Never>?

    init(settings: Settings) {
        self.settings = settings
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
            Task { @MainActor in self?.routeChanged(reason) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.configure()
                self?.onEvent?(.reset)
            }
        }
    }

    // MARK: the category

    /// The category while nobody is listening.
    nonisolated static func atRest(output: AVAudioSession.Port?, keepReady: Bool) -> AVAudioSession.Category {
        output == .bluetoothA2DP && keepReady ? .playAndRecord : .playback
    }

    func configure() {
        listening = false
        try? change(to: .playback)
        // CarPlay may have opened the app: the car's radio goes on until there is something else to hear
        if Self.output == .carAudio { isHeldBack = true } else { activate() }
        settled = Self.output
    }

    /// Not switched on since the start of the app, because of the car.
    private var isHeldBack = false

    /// After a call or Siri the session may be off.
    func activate() {
        isHeldBack = false
        do { try AVAudioSession.sharedInstance().setActive(true); diary("session on, output \(Self.outputText)") } catch { diary("session stays off: \(error)") }
    }

    /// Siri has asked for something to hear. iOS allows an app in the background to begin while Siri asks, maybe not a moment later.
    func activateForSiri() { if isHeldBack { activate() } }

    var isReady: Bool { AVAudioSession.sharedInstance().category == .playAndRecord }

    func listen() throws {
        listening = true
        if !isReady { try change(to: .playAndRecord) }
        let s = AVAudioSession.sharedInstance()
        try s.setActive(true)
        // never the car's microphone: that would bring its voice channel along
        if let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }), s.preferredInput?.portType != .builtInMic {
            try? s.setPreferredInput(mic)
        }
    }

    /// Also when the output or the setting has changed.
    func rest() {
        let began = ProcessInfo.processInfo.systemUptime, wasListening = listening
        listening = false
        if isReady && Self.atRest(output: Self.output, keepReady: settings.keepMicReady) == .playback { try? change(to: .playback) }
        if wasListening { restTook = Int(((ProcessInfo.processInfo.systemUptime - began) * 1000).rounded()) }
    }

    private func change(to category: AVAudioSession.Category) throws {
        // from the first moment on: iOS reports the consequences while it is still working on it
        switchedAt = ProcessInfo.processInfo.systemUptime
        defer {
            switchedAt = ProcessInfo.processInfo.systemUptime
            onSwitch?()
        }
        // .allowBluetooth is missing on purpose: it would allow the hands-free profile, a phone call's sound
        try AVAudioSession.sharedInstance().setCategory(category, mode: .default, options: category == .playback ? [] : [.allowBluetoothA2DP, .defaultToSpeaker])
    }

    // MARK: the output

    /// Whether a change of the output is only the consequence of changing the category.
    private var isSwitching: Bool { listening || ProcessInfo.processInfo.systemUptime - switchedAt < 1.2 }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        guard reason != .categoryChange, reason != .override, !isSwitching else {
            if reason == .oldDeviceUnavailable || reason == .newDeviceAvailable { lookAgain() }
            return
        }
        let before = settled, isWireless = Self.isWireless
        settled = Self.output           // before `rest`, which may move things again
        if reason == .oldDeviceUnavailable { onEvent?(.outputLost) }
        rest()
        if reason == .newDeviceAvailable && isWireless && settled != before { onEvent?(.outputFound) }
    }

    /// Something came or went while the category was being changed. A little later it is clear whether that was us or the car.
    private func lookAgain() {
        look?.cancel()
        look = Task { [weak self] in
            repeat {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if Task.isCancelled { return }
            } while self?.isSwitching == true
            guard let self else { return }
            let before = self.settled, isWireless = Self.isWireless
            self.settled = Self.output
            if Self.isOutside(before) && !Self.isOutside(self.settled) { self.onEvent?(.outputLost) }
            self.rest()
            if !Self.isOutside(before) && isWireless { self.onEvent?(.outputFound) }
        }
    }

    /// False while the car or the headphones that played the music are not (or not yet again) to be heard.
    var isWhereItWas: Bool { !Self.isOutside(settled) || Self.isOutside(Self.output) }

    static var output: AVAudioSession.Port? { AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType }

    /// Not the phone itself.
    nonisolated static func isOutside(_ p: AVAudioSession.Port?) -> Bool { p != nil && p != .builtInSpeaker && p != .builtInReceiver }

    static var isWireless: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.bluetoothA2DP, .carAudio, .bluetoothLE, .airPlay].contains($0.portType) }
    }

    /// "CarPlay, 48 kHz, stereo": what really arrives in the car.
    static var outputText: String {
        let s = AVAudioSession.sharedInstance()
        return describe(output, hz: s.sampleRate, channels: s.outputNumberOfChannels)
    }

    nonisolated static func describe(_ port: AVAudioSession.Port?, hz: Double, channels: Int) -> String {
        let names: [AVAudioSession.Port: String] = [.bluetoothA2DP: "Bluetooth music", .bluetoothHFP: "Bluetooth phone call", .bluetoothLE: "Bluetooth LE",
                                                    .carAudio: "CarPlay", .builtInSpeaker: "iPhone speaker", .builtInReceiver: "iPhone earpiece",
                                                    .headphones: "Headphones", .airPlay: "AirPlay", .usbAudio: "USB", .HDMI: "HDMI", .lineOut: "Line out"]
        guard let port else { return "None" }
        let sound = channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) channels"
        return "\(names[port] ?? port.rawValue), \((hz / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz, \(sound)"
    }
}
