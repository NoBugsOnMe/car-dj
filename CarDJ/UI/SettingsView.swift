import AVFoundation
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: Connection
    @AppStorage("visualizerStyle") private var visualizer = "bars"
    @State private var voices = DJVoice.defaults
    @State private var usage = SongStore.Usage()
    @State private var output = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ConnectionSettings() } label: {
                        HStack(spacing: 14) {
                            Image(systemName: connection.isOffline ? "wifi.exclamationmark" : "checkmark.circle.fill")
                                .font(.system(size: 26)).foregroundColor(connection.isOffline ? .brandOrange : .green).frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(status).font(.body.weight(.semibold))
                                Text(statusDetail).font(.footnote).foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("connection")
                }

                Section {
                    Toggle("Stop when I stop talking", isOn: $settings.autoStop)
                    if settings.autoStop {
                        Picker("Pause that ends a request", selection: $settings.pause) {
                            Text("Short").tag(Settings.Pause.short)
                            Text("Normal").tag(Settings.Pause.normal)
                            Text("Long").tag(Settings.Pause.long)
                        }
                    }
                    Toggle("Sounds", isOn: $settings.sounds)
                    Toggle("Vibration", isOn: $settings.haptics)
                } header: { Text("Listening") } footer: {
                    Text("Tap the microphone and speak. Tap again to send at once, swipe down to cancel, or hold it while you talk.")
                }

                Section {
                    Picker("Speak", selection: $settings.speak) {
                        Text("Always").tag(Settings.Speak.everything)
                        Text("New music and answers").tag(Settings.Speak.mixes)
                        Text("Never").tag(Settings.Speak.off)
                    }
                    if settings.speak != .off {
                        Picker("Voice", selection: $settings.djVoice) {
                            ForEach(voices) { Text($0.name).tag($0.id) }
                            Text("This iPhone's voice").tag("iphone")
                        }
                        Button { model.playVoiceSample() } label: { Label("Hear it", systemImage: "play.circle.fill") }
                    }
                } header: { Text("The DJ's voice") } footer: {
                    if settings.djVoice == "iphone" { Text("Better voices can be downloaded in the iPhone's Settings: Accessibility, Spoken Content, Voices.") }
                }

                Section {
                    Toggle("Even loudness", isOn: $settings.evenLoudness)
                    Toggle("Skip silence between songs", isOn: $settings.skipSilence)
                    Toggle("Keep the microphone ready", isOn: $settings.keepMicReady)
                    Picker("Quality on cellular", selection: $settings.cellularQuality) {
                        Text("High (256 kbps)").tag(256)
                        Text("Medium (160 kbps)").tag(160)
                        Text("Saver (96 kbps)").tag(96)
                    }
                    Picker("Visualizer", selection: $visualizer) {
                        Text("Bars").tag("bars")
                        Text("Wave").tag("wave")
                        Text("Off").tag("off")
                    }
                } header: { Text("Sound") } footer: {
                    Text("Loudness, silence and quality change from the next song on. With the microphone kept ready it opens a little faster over "
                         + "Bluetooth. Turn that off if music sounds like a phone call in your car.")
                }

                Section {
                    Stepper("Load \(settings.cacheAhead) songs ahead", value: $settings.cacheAhead, in: 1...15)
                    Picker("Keep on this phone", selection: $settings.cacheLimitGB) {
                        ForEach([1, 2, 5, 10, 20], id: \.self) { Text("\($0) GB").tag($0) }
                    }
                    LabeledContent("Saved now", value: "\(usage.songs) songs, \(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file))")
                    Button(role: .destructive) {
                        Task {
                            await model.player.songs.removeAll()
                            await CoverStore.shared.removeAll()
                            usage = await model.player.songs.usage
                        }
                    } label: { Label("Remove saved songs", systemImage: "trash") }
                } header: { Text("Saved songs") } footer: {
                    Text("Songs you have heard stay on the phone, the oldest make room for new ones. They play without a connection.")
                }

                Section {
                    Picker("Keep the screen on", selection: $settings.keepAwake) {
                        Text("Never").tag(Settings.KeepAwake.off)
                        Text("While charging").tag(Settings.KeepAwake.charging)
                        Text("Always").tag(Settings.KeepAwake.always)
                    }
                    Toggle("Play when the car connects", isOn: $settings.playWhenCarConnects)
                    Toggle("Press Previous twice to talk", isOn: $settings.wheelTalk)
                    Toggle("Heart on the lock screen", isOn: $settings.lockScreenHeart)
                    TextField("Greeting in CarPlay", text: $settings.carGreeting, prompt: Text("Greeting in CarPlay (optional)"))
                        .submitLabel(.done)
                } header: { Text("In the car") } footer: {
                    Text("Playing when the car connects works while Car DJ is still open in the background. "
                         + "With “twice to talk”, two quick presses of Previous on the steering wheel open the microphone; going back a song then takes a moment longer. "
                         + "The iPhone may show the heart where the Previous button was. "
                         + "The greeting is shown for a moment when Car DJ opens on a CarPlay screen. It stays on this phone.")
                }

                Section {
                    phrase("“Ask Car DJ for music”", "Siri asks what you want to hear")
                    phrase("“Talk to Car DJ”", "opens the app, listening")
                    phrase("“Continue my book in Car DJ”", "goes on where you stopped")
                    phrase("“What's playing in Car DJ”", "")
                } header: { Text("Say to Siri") } footer: {
                    Text("In the Shortcuts app, an automation “When my car connects by Bluetooth” can run “Resume music” or open cardj://listen.")
                }

                Section {
                    if let t = model.times { LabeledContent("Last request", value: Self.describe(t)) }
                    LabeledContent("Sound output", value: output)
                    LabeledContent("Version", value: "\(AppEnvironment.version) (\(AppEnvironment.build))")
                    Button { model.sheet = .whatsNew } label: { Label("What's new", systemImage: "sparkles") }
                } header: { Text("About") }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { model.sheet = nil }.type(17, .semibold) }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { _ in
                output = AudioSession.outputText
            }
            .task {
                output = AudioSession.outputText
                usage = await model.player.songs.usage
                let list = await model.voices()
                if !list.isEmpty { voices = list }
            }
        }
    }

    private var status: String {
        switch connection.state {
        case .unknown: return connection.checking ? "Checking…" : "Connection"
        case .online: return "Connected to home"
        case .offline: return "Not connected"
        }
    }

    private var statusDetail: String {
        switch connection.state {
        case .online(let h): return h.tracks > 0 ? "\(h.tracks.formatted()) songs ready" : "The DJ is there"
        case .offline(let e): return e.errorDescription ?? ""
        case .unknown: return "Addresses and login"
        }
    }

    private func phrase(_ words: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(words)
            if !what.isEmpty { Text(what).font(.footnote).foregroundColor(.secondary) }
        }
    }

    static func describe(_ t: ResponseTimes) -> String {
        func s(_ ms: Int) -> String { (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1))) + " s" }
        var parts: [String] = []
        if let h = t.heard { parts.append("understood \(s(h))") }
        if let a = t.answer { parts.append("answer \(s(a))") }
        if let x = t.sound { parts.append("sound \(s((t.answer ?? 0) + x))") }
        if let x = t.wordToSound ?? t.wordToAnswer { parts.append("\(s(x)) after your last word") }
        return parts.isEmpty ? "–" : parts.joined(separator: ", ")
    }
}

/// Addresses and login, with a test that says what is wrong.
struct ConnectionSettings: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var model: AppModel
    @State private var results: [(name: String, ok: Bool, text: String)] = []
    @State private var testing = false

    var body: some View {
        Form {
            ConnectionFields()
            Section {
                Button {
                    testing = true
                    Task {
                        results = await model.testConnection()
                        testing = false
                    }
                } label: {
                    HStack {
                        Text("Test the connection").fontWeight(.semibold)
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing)
                ForEach(results, id: \.name) { r in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundColor(r.ok ? .green : .brandOrange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).fontWeight(.semibold)
                            Text(r.text).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Connection")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ConnectionFields: View {
    @EnvironmentObject private var settings: Settings

    var body: some View {
        Section {
            row("Address") { address("DJ address", "http://my-pc:8095", $settings.djURL) }
            row("Token") { SecureField("DJ token", text: $settings.djToken, prompt: Text("from the PC")).textInputAutocapitalization(.never).autocorrectionDisabled() }
        } header: { Text("The DJ on your PC") } footer: { Text("The token is in the file dj\\secrets\\token.txt on the PC.") }
        Section {
            row("Address") { address("Navidrome address", "http://my-pc:4533", $settings.navidromeURL) }
            row("User") { TextField("User name", text: $settings.username, prompt: Text("name")).textInputAutocapitalization(.never).autocorrectionDisabled() }
            row("Password") { SecureField("Password", text: $settings.password, prompt: Text("password")) }
        } header: { Text("Your music (Navidrome)") } footer: { Text("Password and token are kept in the iPhone's Keychain. Away from home, both addresses work over WireGuard.") }
    }

    private func row<Field: View>(_ title: String, @ViewBuilder _ field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundColor(.secondary).frame(minWidth: 82, alignment: .leading).layoutPriority(1).accessibilityHidden(true)
            field()
        }
    }

    private func address(_ title: String, _ example: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(example))
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityLabel(title)
    }
}

/// The very first start: nothing works before this is filled in.
struct SetupView: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var model: AppModel
    @State private var results: [(name: String, ok: Bool, text: String)] = []
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform").font(.system(size: 34, weight: .bold)).foregroundColor(.white)
                            .frame(width: 78, height: 78).background(Circle().fill(LinearGradient.brand))
                        Text("Welcome to Car DJ").font(.system(.title, design: .rounded).weight(.bold))
                        Text("It plays your own music from your PC at home. Tell it where that is, once.")
                            .font(.body).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                ConnectionFields()
                Section {
                    Button {
                        testing = true
                        Task {
                            results = await model.testConnection()
                            testing = false
                            if results.allSatisfy(\.ok) {
                                model.sheet = nil
                                model.becameActive()
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if testing { ProgressView() } else { Text("Connect").fontWeight(.bold) }
                            Spacer()
                        }
                    }
                    .disabled(testing || !settings.isConfigured)
                    ForEach(results.filter { !$0.ok }, id: \.name) { r in
                        Label("\(r.name): \(r.text)", systemImage: "xmark.octagon.fill").font(.footnote).foregroundColor(.brandOrange)
                    }
                }
            }
            .toolbar { Button("Later") { model.sheet = nil } }
        }
    }
}

/// Once after an update.
struct WhatsNewView: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var model: AppModel

    private let news: [(String, String, String)] = [
        ("mic.fill", "Just talk, get music", "One tap. It stops when you do, and the DJ is already thinking while you pause for breath."),
        ("square.grid.2x2.fill", "Your whole library", "Albums, DJ mixes, audiobooks and stations, by voice or by touch."),
        ("arrow.uturn.backward", "Misheard?", "Tap what you meant, or go back to what was playing."),
        ("car.fill", "Full sound with CarPlay", "Music uses the car's music channel, not the phone channel."),
        ("speaker.wave.2.fill", "Even sound", "Songs are equally loud, and the silence between them is gone."),
        ("iphone", "Dead zones", "Songs you've heard stay on the phone and play without a connection."),
        ("star.fill", "Your own buttons", "Pin what you ask for often. The sleep timer and more are behind the three dots."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("New in Car DJ \(AppEnvironment.version)")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .padding(.top, 28)
                    ForEach(news, id: \.1) { n in
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: n.0).font(.system(size: 20, weight: .semibold)).foregroundColor(.white)
                                .frame(width: 46, height: 46).background(Circle().fill(LinearGradient.brand))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(n.1).font(.headline)
                                Text(n.2).font(.subheadline).foregroundColor(.secondaryText).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            Button {
                settings.seenVersion = AppEnvironment.version
                model.sheet = nil
            } label: {
                Text("Let's go").type(19, .bold, .rounded).foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 58).background(Capsule().fill(Color.white))
            }
            .buttonStyle(PressStyle())
            .padding(20)
        }
        .background(Backdrop())
        .onDisappear { settings.seenVersion = AppEnvironment.version }
    }
}
