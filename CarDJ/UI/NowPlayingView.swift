import SwiftUI

/// The home of the app: what is playing, and the microphone.
struct NowPlayingView: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                WideLayout(size: g.size)
            } else {
                TallLayout(size: g.size)
            }
        }
        // the screen has to fit, so very large text stops here; lists and settings grow all the way
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct TallLayout: View {
    let size: CGSize
    @EnvironmentObject private var player: Player

    var body: some View {
        let small = size.height < 700
        VStack(spacing: 0) {
            Header()
            if player.current == nil {
                Welcome().frame(maxHeight: .infinity)
            } else {
                // the cover takes what the rest leaves, so everything fits on every phone and with every text size
                GeometryReader { g in
                    ArtworkView(side: max(40, min(g.size.width - 8, g.size.height - (small ? 18 : 28))))
                        .frame(width: g.size.width, height: g.size.height)
                }
                SongInfo()
                TimeStrip(height: small ? 34 : 46).padding(.top, small ? 2 : 8)
                Transport(small: small).padding(.top, small ? 0 : 8)
                AdjustRow().padding(.top, small ? 4 : 10)
            }
            BottomBar(mic: small ? 88 : 104).padding(.top, small ? 12 : 16).padding(.bottom, small ? 14 : 6)
        }
        .padding(.horizontal, 20)
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .top) { CardStack().padding(.top, 56).padding(.horizontal, 14) }
    }
}

/// The phone lies on its side in a holder: cover, song and controls, and the microphone under the thumb.
private struct WideLayout: View {
    let size: CGSize
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let side = min(size.height - 96, size.width * 0.32)
        HStack(spacing: 22) {
            if player.current == nil {
                VStack(spacing: 0) {
                    Header()
                    Welcome().frame(maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 8) {
                    Header().frame(width: max(side, 230))
                    Spacer(minLength: 0)
                    ArtworkView(side: side)
                    Spacer(minLength: 0)
                }
                .frame(width: max(side, 230))
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SongInfo()
                    TimeStrip(height: 38).padding(.top, 4)
                    Transport(small: true).padding(.top, 2)
                    Spacer(minLength: 4)
                    AdjustRow()
                    Spacer(minLength: 0)
                }
            }
            VStack(spacing: 18) {
                RoundButton(symbol: "square.grid.2x2.fill", label: "Library", size: 54) { model.sheet = .library }
                MicButton(size: 100)
                RoundButton(symbol: "list.bullet", label: "Up next", size: 54) { model.sheet = .queue }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .top) { CardStack().frame(maxWidth: 470).padding(.top, 8) }
    }
}

// MARK: the pieces

private struct Header: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var connection: Connection

    var body: some View {
        HStack(spacing: 10) {
            RoundButton(symbol: "gearshape.fill", label: "Settings", size: 44) { model.sheet = .settings }
            Button(action: model.showMix) {
                VStack(spacing: 2) {
                    Text(player.current == nil ? "Car DJ" : model.mix.title.isEmpty ? "Car DJ" : model.mix.title)
                        .type(16, .bold, .rounded)
                        .foregroundColor(.white)
                    subtitle.type(12, .medium)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .accessibilityHint("Shows what the DJ said")
            RoundButton(symbol: "ellipsis", label: "More", size: 44) { model.sheet = .actions }
                .opacity(player.current == nil ? 0 : 1)
                .disabled(player.current == nil)
        }
        .frame(height: 48)
    }

    @ViewBuilder private var subtitle: some View {
        if let p = connection.problem {
            Label(p == .noNetwork ? "Phone is offline" : "Can't reach home", systemImage: "wifi.exclamationmark").foregroundColor(.brandOrange)
        } else if let s = player.sleep {
            SleepLabel(sleep: s).foregroundColor(.secondaryText)
        } else if player.current != nil {
            Text(kind).foregroundColor(.secondaryText)
        }
    }

    private var kind: String {
        switch model.mix.kind {
        case "album": return "Album"
        case "artist": return "Artist"
        case "mix": return "DJ mix"
        case "spoken": return "Spoken word"
        case "station": return "Station"
        case "playlist": return "Playlist"
        case "recording": return "Recording"
        default: return "Picked for you"
        }
    }
}

struct SleepLabel: View {
    let sleep: Player.Sleep

    var body: some View {
        switch sleep {
        case .afterTrack:
            Label("Stops after this one", systemImage: "moon.zzz.fill")
        case .at(let date):
            TimelineView(.periodic(from: .now, by: 20)) { t in
                Label("Stops in \(max(1, Int((date.timeIntervalSince(t.date) / 60).rounded(.up)))) min", systemImage: "moon.zzz.fill")
            }
        }
    }
}

/// The cover. Swipe it to skip.
private struct ArtworkView: View {
    let side: CGFloat
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var settings: Settings
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var drag: CGFloat = 0

    var body: some View {
        CoverView(id: player.current?.coverID, size: .full, symbol: player.current?.kind.symbol ?? "music.note", corner: 20)
            .id(player.queue.current?.id)
            .transition(.opacity)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .offset(x: drag)
            .rotationEffect(.degrees(calm ? 0 : Double(drag) / 40))
            .animation(.easeInOut(duration: 0.35), value: player.queue.current?.id)
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { drag = $0.translation.width * 0.7 }
                    .onEnded { v in
                        let far = abs(v.predictedEndTranslation.width) > 130
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { drag = 0 }
                        guard far else { return }
                        Haptics.tap(settings)
                        if v.translation.width < 0 { player.next() } else { player.previous() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Cover")
            .accessibilityHidden(true)
    }
}

private struct SongInfo: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.current?.known == true ? player.current?.title ?? "" : "…")
                    .type(25, .bold, .rounded)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(player.current?.artist ?? "")
                    .type(18, .medium)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(detail)
                    .type(14)
                    .foregroundColor(.secondaryText)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            RoundButton(symbol: player.current?.liked == true ? "heart.fill" : "heart",
                        label: player.current?.liked == true ? "Remove from favorites" : "Add to favorites",
                        size: 52, active: player.current?.liked == true, action: model.toggleLike)
        }
    }

    private var detail: String {
        guard let t = player.current else { return "" }
        if let part = t.part { return t.album.isEmpty ? part : "\(part) · \(t.album)" }
        return t.albumLine.isEmpty ? " " : t.albumLine
    }
}

/// The visualizer standing on the position line; drag the line to move.
private struct TimeStrip: View {
    let height: CGFloat
    @EnvironmentObject private var player: Player

    var body: some View {
        VStack(spacing: 0) {
            Visualizer(playing: player.status == .playing).frame(height: height)
            Scrubber(clock: player.clock, seek: player.seek)
        }
    }
}

struct Scrubber: View {
    @ObservedObject var clock: PlayClock
    let seek: @MainActor (Double) -> Void
    @Environment(\.palette) private var palette
    @State private var dragging: Double?

    var body: some View {
        let total = clock.duration
        let shown = dragging ?? (total > 0 ? min(clock.elapsed, total) : clock.elapsed)
        VStack(spacing: 5) {
            GeometryReader { g in
                let part = total > 0 ? min(1, max(0, shown / total)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2)).frame(height: dragging == nil ? 5 : 9)
                    Capsule().fill(palette.bright).frame(width: max(5, g.size.width * part), height: dragging == nil ? 5 : 9)
                    Circle().fill(Color.white)
                        .frame(width: dragging == nil ? 15 : 26, height: dragging == nil ? 15 : 26)
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .offset(x: g.size.width * part - (dragging == nil ? 7.5 : 13))
                        .opacity(total > 0 ? 1 : 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard total > 0 else { return }
                            dragging = min(1, max(0, v.location.x / g.size.width)) * total
                        }
                        .onEnded { _ in
                            if let d = dragging { seek(d) }
                            dragging = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 26)
            HStack {
                Text(Clock.text(shown))
                Spacer()
                Text(total > 0 ? "−" + Clock.text(total - shown) : "")
            }
            .type(13, .medium).monospacedDigit()
            .foregroundColor(dragging == nil ? .secondaryText : .white)
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Clock.text(shown)) of \(Clock.text(total))")
        .accessibilityAdjustableAction { d in seek(clock.elapsed + (d == .increment ? 15 : -15)) }
    }
}

private struct Transport: View {
    let small: Bool
    @EnvironmentObject private var player: Player

    var body: some View {
        HStack(spacing: 0) {
            button("backward.fill", "Previous", player.long ? 26 : 32, action: player.previous)
            if player.long {
                Spacer(minLength: 0)
                button("gobackward.15", "Back 15 seconds", 31) { player.skip(by: -15) }
            }
            Spacer(minLength: 0)
            Button(action: player.toggle) {
                ZStack {
                    Circle().fill(Color.white)
                    if player.status == .loading || player.status == .waiting {
                        ProgressView().progressViewStyle(.circular).tint(.black).scaleEffect(1.4)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.black)
                            .offset(x: player.isPlaying ? 0 : 3)
                    }
                }
                .frame(width: small ? 68 : 76, height: small ? 68 : 76)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer(minLength: 0)
            if player.long {
                button("goforward.30", "Forward 30 seconds", 31) { player.skip(by: 30) }
                Spacer(minLength: 0)
            }
            button("forward.fill", "Next", player.long ? 26 : 32, action: player.next)
        }
        .padding(.horizontal, player.long ? 0 : 22)
        .frame(maxWidth: 420)
    }

    private func button(_ symbol: String, _ label: String, _ size: CGFloat, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 60, height: 60)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.85))
        .accessibilityLabel(label)
    }
}

/// One-touch wishes about what is on.
private struct AdjustRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var settings: Settings
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if player.isSpoken {
                    ForEach([1.0, 1.25, 1.5, 1.75], id: \.self) { s in
                        Button { player.setSpeed(s) } label: {
                            Chip(title: s == 1 ? "1×" : "\(s.formatted())×", prominent: abs(settings.spokenSpeed - s) < 0.01)
                        }
                        .accessibilityLabel("Speed \(s.formatted())")
                    }
                } else if player.long {
                    wish("Another mix", "shuffle", "play another mix")
                    wish("Songs like this", "music.note", "play songs like this")
                } else {
                    wish("More like this", "plus.circle", "more like this")
                    wish("Livelier", "bolt.fill", "more upbeat")
                    wish("Calmer", "leaf.fill", "calmer")
                    wish("Something else", "arrow.triangle.2.circlepath", "play something different")
                }
            }
            .padding(.horizontal, 20)
        }
        // on its side the row ends next to the microphone, not at the edge of the screen: fade out there
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, height == .compact ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 30)
            }
        }
        .padding(.horizontal, -20)
        .buttonStyle(PressStyle())
    }

    private func wish(_ title: String, _ symbol: String, _ text: String) -> some View {
        Button { model.ask(text, source: "pick") } label: { Chip(title: title, symbol: symbol) }
    }
}

private struct BottomBar: View {
    let mic: CGFloat
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            RoundButton(symbol: "square.grid.2x2.fill", label: "Library", size: 60) { model.sheet = .library }
            Spacer()
            MicButton(size: mic)
            Spacer()
            RoundButton(symbol: "list.bullet", label: "Up next", size: 60) { model.sheet = .queue }
        }
        .padding(.horizontal, 14)
    }
}

/// The one thing to press. Tap: it listens until you have finished. Hold: it listens while you hold.
struct MicButton: View {
    let size: CGFloat
    @EnvironmentObject private var talk: Talk
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var down = false

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient.brand).opacity(0.28).frame(width: size, height: size).scaleEffect(1.16)
            Circle().fill(LinearGradient.brand)
                .shadow(color: Color.brandPink.opacity(0.45), radius: 16, y: 6)
            Image(systemName: "mic.fill")
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundColor(.white)
                .opacity(talk.phase == .working ? 0.35 : 1)
            if talk.phase == .working { WorkingRing(size: size * 0.8) }
        }
        .frame(width: size, height: size)
        .scaleEffect(down && !calm ? 0.93 : 1)
        .animation(.easeOut(duration: 0.12), value: down)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !down else { return }
                    down = true
                    talk.press()
                }
                .onEnded { _ in
                    down = false
                    talk.release()
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Talk to the DJ")
        .accessibilityHint("Say what you want to hear")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { talk.toggle() }
        .accessibilityIdentifier("mic")
    }
}

struct WorkingRing: View {
    let size: CGFloat
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(Color.white, style: StrokeStyle(lineWidth: max(3, size * 0.055), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityHidden(true)
    }
}

/// Nothing is playing yet: a greeting and a few things to start with.
private struct Welcome: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var settings: Settings
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        let low = height == .compact
        VStack(spacing: low ? 14 : 26) {
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Text(library.home.greeting.isEmpty ? "Hello" : library.home.greeting)
                    .type(34, .bold, .rounded)
                Text("Tap the microphone and say\(low ? " " : "\n")what you want to hear.")
                    .type(18)
                    .foregroundColor(.secondaryText)
                    .multilineTextAlignment(.center)
            }
            PickGrid(picks: Array((settings.presets + library.picks).prefix(4)), columns: low ? 4 : 2).padding(.horizontal, -20)
            Spacer(minLength: 0)
        }
    }
}

// MARK: the DJ's answer

private struct CardStack: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var talk: Talk
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack(alignment: .top) {
            if let card = model.card {
                CardView(card: card)
                    .transition(calm ? .opacity : .move(edge: .top).combined(with: .opacity))
            } else if talk.phase == .working && !talk.showing {
                HStack(spacing: 12) {
                    WorkingRing(size: 20)
                    Text(talk.heard ?? "One moment…").type(17, .semibold).lineLimit(1)
                }
                .padding(.horizontal, 20)
                .frame(height: 50)
                .background(Capsule().fill(.ultraThinMaterial))
                .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.card)
        .animation(.easeInOut(duration: 0.2), value: talk.phase)
    }
}

private struct CardView: View {
    let card: Card
    @EnvironmentObject private var model: AppModel
    @Environment(\.verticalSizeClass) private var height
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: card.problem == nil ? "waveform" : "exclamationmark.triangle.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(card.problem == nil ? AnyShapeStyle(LinearGradient.brand) : AnyShapeStyle(Color.brandOrange)))
                VStack(alignment: .leading, spacing: 4) {
                    if let h = card.heard, !h.isEmpty {
                        Text("“\(h)”").type(14, .medium).foregroundColor(.secondaryText).lineLimit(2)
                    }
                    Text(card.text.isEmpty ? "Did you mean something else?" : card.text)
                        .type(18, .semibold)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { model.hideCard() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundColor(.secondaryText)
                        .frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
            }
            if height == .compact {
                // on its side everything goes into one row, so the player's buttons below stay free
                if hasButtons { chips { choices; buttons } }
            } else {
                if !card.choices.isEmpty {
                    Text("Did you mean").type(13, .semibold).foregroundColor(.faintText)
                    chips { choices }
                }
                if card.undo || card.retry || card.problem?.isConnection == true { chips { buttons } }
            }
        }
        .buttonStyle(PressStyle())
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .offset(y: min(0, drag))
        .gesture(DragGesture(minimumDistance: 12)
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                if v.predictedEndTranslation.height < -60 { model.hideCard() }
                withAnimation(.spring()) { drag = 0 }
            })
        .accessibilityIdentifier("card")
    }

    private var hasButtons: Bool { !card.choices.isEmpty || card.undo || card.retry || card.problem?.isConnection == true }

    /// A row that scrolls to the edges of the card.
    private func chips<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8, content: content).padding(.horizontal, 14)
        }
        .padding(.horizontal, -14)
    }

    private var choices: some View {
        ForEach(card.choices) { item in
            Button { model.choose(item) } label: { Chip(title: item.title, symbol: item.kind.symbol) }
                .accessibilityHint("Did you mean this? \(item.subtitle)")
        }
    }

    @ViewBuilder private var buttons: some View {
        if card.retry {
            Button(action: model.sendAgain) { Chip(title: "Try again", symbol: "arrow.clockwise", prominent: true) }
        }
        if card.problem?.isConnection == true {
            Button(action: model.playSaved) { Chip(title: "Play saved songs", symbol: "iphone") }
        }
        if card.undo {
            Button(action: model.undo) { Chip(title: "Back to what was playing", symbol: "arrow.uturn.backward") }
        }
    }
}
