import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var testResult = ""
    @State private var testing = false
    @State private var voiceList: [DJVoice] = DJVoice.defaults

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Navidrome"), footer: Text("For example http://your-pc:4533 (works over WireGuard too).")) {
                    TextField("Server address", text: $settings.navidromeURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $settings.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $settings.password)
                }
                Section(header: Text("DJ service"), footer: Text("For example http://your-pc:8095. The token is in dj\\secrets\\token.txt on the PC.")) {
                    TextField("Service address", text: $settings.djURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Token", text: $settings.djToken)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section(header: Text("DJ voice"), footer: Text("Voices run on the PC. “iPhone voice” uses the phone's best installed voice (iOS Settings → Accessibility → Spoken Content → Voices).")) {
                    Toggle("Announce each new mix", isOn: $settings.announce)
                    Picker("Voice", selection: $settings.djVoice) {
                        ForEach(voiceList, id: \.id) { v in Text(v.name).tag(v.id) }
                        Text("iPhone voice").tag("iphone")
                    }
                    Button("Play sample") {
                        model.announce("Easy downtempo grooves for the ride home. Sit back, I've got you.")
                    }
                }
                Section(header: Text("Playback")) {
                    Stepper("Download \(settings.cacheAhead) songs ahead", value: $settings.cacheAhead, in: 1...10)
                }
                Section {
                    Button(testing ? "Testing…" : "Test connection") {
                        testing = true
                        Task {
                            testResult = await model.testConnection()
                            testing = false
                        }
                    }
                    .disabled(testing)
                    if !testResult.isEmpty {
                        Text(testResult).font(.footnote)
                    }
                }
                Section(footer: Text("Siri: say “DJ in Car DJ”, then what you want to hear. Session \(settings.sessionID)")) {
                    EmptyView()
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .task {
                let list = await model.voices()
                if !list.isEmpty { voiceList = list.map { DJVoice(id: $0.id, name: $0.name) } }
            }
        }
    }
}

/// A voice the DJ service offers (shown before the list arrives from the PC, or when it can't be reached).
struct DJVoice {
    let id: String
    let name: String
    static let defaults = [DJVoice(id: "af_heart", name: "Heart (American, warm)"),
                           DJVoice(id: "af_bella", name: "Bella (American, smooth)"),
                           DJVoice(id: "af_nicole", name: "Nicole (American, whispery)")]
}
