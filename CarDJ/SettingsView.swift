import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var testResult = ""
    @State private var testing = false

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
                Section(header: Text("Playback")) {
                    Toggle("Announce each new mix", isOn: $settings.announce)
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
        }
    }
}
