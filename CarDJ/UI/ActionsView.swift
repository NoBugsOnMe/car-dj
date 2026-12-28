import AVKit
import SwiftUI

/// "More": things to do with the song that is on, as large rows.
struct ActionsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var settings: Settings
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let t = player.current {
                    HStack(spacing: 14) {
                        CoverView(id: t.coverID, symbol: t.kind.symbol, corner: 10).frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(.headline).lineLimit(2)
                            Text(t.artist).font(.subheadline).foregroundColor(.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        OutputPicker().frame(width: 48, height: 48).background(Circle().fill(Color.surface)).accessibilityLabel("Play on")
                    }
                }
                group {
                    if player.long {
                        row("arrow.counterclockwise", "Start over") { player.seek(to: 0) }
                    } else {
                        row("plus.circle", "More like this") { model.ask("more like this", source: "pick") }
                        if let artist = player.current?.artist, !artist.isEmpty {
                            row("person.fill", "More by \(artist)") { model.ask("play more by \(artist)", source: "pick") }
                        }
                        if let album = player.current?.album, !album.isEmpty {
                            row("square.stack.fill", "Play the album \(album)") { model.ask("play this album", source: "pick") }
                        }
                    }
                }
                group {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Sleep timer", systemImage: "moon.zzz.fill").font(.body.weight(.medium))
                            Spacer()
                            if let s = player.sleep { SleepLabel(sleep: s).labelStyle(.titleOnly).font(.subheadline).foregroundColor(.secondaryText) }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                if player.sleep != nil { timer("Off", -1) }
                                timer(player.long ? "End of part" : "This song", 0)
                                ForEach([15, 30, 45, 60, 90], id: \.self) { timer("\($0) min", $0) }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.horizontal, -16)
                    }
                    .padding(.vertical, 12)
                }
                if player.isSpoken {
                    group {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Speed", systemImage: "speedometer").font(.body.weight(.medium))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach([0.8, 1.0, 1.2, 1.35, 1.5, 1.75, 2.0], id: \.self) { s in
                                        Button { player.setSpeed(s) } label: { Chip(title: "\(s.formatted())×", prominent: abs(settings.spokenSpeed - s) < 0.01) }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .padding(.horizontal, -16)
                        }
                        .padding(.vertical, 12)
                    }
                }
                group {
                    row("music.note.list", "Save this mix as a playlist", closes: false) { naming = true }
                    if !player.long {
                        row("person.fill.xmark", "Skip this artist today") { model.ask("skip this artist today", source: "pick") }
                        row("hand.thumbsdown.fill", "Never play this again") { model.dislikeCurrent() }
                    }
                }
            }
            .padding(20)
        }
        .background(Color(white: 0.09).ignoresSafeArea())
        .buttonStyle(PressStyle(scale: 0.98))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .alert("Save as playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                model.sheet = nil
                if !n.isEmpty { model.ask("save this mix as \(n)", source: "text") }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.surface))
    }

    private func row(_ symbol: String, _ title: String, closes: Bool = true, action: @escaping @MainActor () -> Void) -> some View {
        Button {
            if closes { model.sheet = nil }
            action()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(width: 28)
                Text(title).font(.body.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundColor(.white)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
    }

    private func timer(_ title: String, _ minutes: Int) -> some View {
        Button {
            player.setSleep(minutes: minutes)
            model.sheet = nil
        } label: { Chip(title: title) }
    }
}

/// Apple's own button to choose where the music plays.
struct OutputPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .white
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
