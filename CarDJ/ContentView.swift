import SwiftUI

/// One big screen for the car: what's playing, the DJ's line, a large mic button, the transport.
struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var player: Player
    @EnvironmentObject var settings: Settings
    @State private var showSettings = false
    @State private var showQueue = false
    @State private var showEQ = false
    @State private var typed = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                nowPlaying
                Scrubber()
                Text(model.summary)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                if let h = model.heard, !h.isEmpty {
                    Text("“\(h)”").font(.subheadline).italic().foregroundColor(.secondary).lineLimit(2)
                }
                if let e = model.error {
                    Text(e).font(.footnote).foregroundColor(.orange).multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
                micButton
                transport
                HStack {
                    TextField("Or type a request", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit(sendTyped)
                    Button(action: sendTyped) { Image(systemName: "paperplane.fill") }
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding()
            .navigationTitle("Car DJ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showQueue = true } label: { Image(systemName: "list.bullet") }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 16) {
                        Button { showEQ = true } label: { Image(systemName: "slider.vertical.3") }
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showEQ) { EQView() }
            .sheet(isPresented: $showQueue) { QueueView() }
            .onAppear { if !settings.isConfigured { showSettings = true } }
        }
    }

    private var nowPlaying: some View {
        HStack(spacing: 14) {
            Group {
                if let img = player.artwork {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.gray.opacity(0.25)
                        Image(systemName: "music.note").font(.largeTitle).foregroundColor(.secondary)
                    }
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(player.current?.title.isEmpty == false ? player.current!.title : "Nothing playing")
                    .font(.title3).bold().lineLimit(2)
                Text(player.current?.artist ?? "").font(.body).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var micButton: some View {
        Button(action: model.micTapped) {
            ZStack {
                Circle()
                    .fill(model.isRecording ? Color.red : Color.accentColor)
                    .frame(width: 150, height: 150)
                    .shadow(radius: model.isRecording ? 16 : 4)
                if model.isBusy && !model.isRecording {
                    ProgressView().scaleEffect(2).tint(.white)
                } else {
                    Image(systemName: model.isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
        }
        .accessibilityLabel(model.isRecording ? "Stop and send" : "Ask the DJ")
    }

    private var transport: some View {
        HStack(spacing: 48) {
            Button(action: player.previous) { Image(systemName: "backward.fill") }
            Button(action: player.togglePlay) { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
            Button(action: player.next) { Image(systemName: "forward.fill") }
        }
        .font(.system(size: 34))
        .padding(.vertical, 6)
    }

    private func sendTyped() {
        let t = typed.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        typed = ""
        Task { await model.ask(t) }
    }
}

/// Song position you can drag; elapsed and remaining time under it.
struct Scrubber: View {
    @EnvironmentObject var player: Player
    @State private var dragging: Double?

    var body: some View {
        let d = player.duration
        let shown = dragging ?? min(player.elapsed, d)
        VStack(spacing: 2) {
            Slider(value: Binding(get: { shown }, set: { dragging = $0 }), in: 0...max(d, 1),
                   onEditingChanged: { editing in
                       if !editing, let t = dragging {
                           player.seek(to: t)
                           dragging = nil
                       }
                   })
                .disabled(d <= 0)
            HStack {
                Text(Self.time(shown))
                Spacer()
                Text("-" + Self.time(max(0, d - shown)))
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(.secondary)
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.isFinite ? s : 0)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct EQView: View {
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Presets")) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(Equalizer.presets, id: \.name) { p in
                                Button(p.name) { settings.eq = p.gains }
                                    .buttonStyle(.bordered)
                                    .tint(settings.eq == p.gains ? .accentColor : .gray)
                            }
                        }
                    }
                }
                Section(header: Text("Bands"), footer: Text("Bass 100 Hz, mid 1 kHz, treble 8 kHz. Boosts lower the overall level a little so loud songs don't distort.")) {
                    band("Bass", $settings.eq.bass)
                    band("Mid", $settings.eq.mid)
                    band("Treble", $settings.eq.treble)
                }
            }
            .navigationTitle("EQ")
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func band(_ name: String, _ value: Binding<Float>) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(name)
                Spacer()
                Text(String(format: "%+.1f dB", value.wrappedValue)).monospacedDigit().foregroundColor(.secondary)
            }
            Slider(value: value, in: -9...9, step: 0.5)
        }
    }
}

struct QueueView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { i, t in
                    Button { player.play(at: i) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(t.title.isEmpty ? "…" : t.title).lineLimit(1)
                                Text(t.artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if i == player.index { Image(systemName: "speaker.wave.2.fill").foregroundColor(.accentColor) }
                        }
                    }
                    .foregroundColor(i < player.index ? .secondary : .primary)
                }
            }
            .navigationTitle("Up next")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
