import SwiftUI

/// Everything on top of each other: the player, the listening screen, short notices, and the sheets.
struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var talk: Talk
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var palette = Palette.standard

    var body: some View {
        ZStack {
            Backdrop()
            NowPlayingView().accessibilityHidden(talk.showing)
            // It is always there and only shown and hidden. Coming and going with an animation, it once stayed behind
            // invisibly and caught every touch.
            ListeningView(on: talk.showing)
                .opacity(talk.showing ? 1 : 0)
                .scaleEffect(talk.showing || calm ? 1 : 1.04)
                .allowsHitTesting(talk.showing)
                .accessibilityHidden(!talk.showing)
        }
        .overlay(alignment: .bottom) { if model.sheet == nil { NoticeView().padding(.bottom, 150) } }
        .animation(.easeOut(duration: 0.22), value: talk.showing)
        .environment(\.palette, palette)
        .onReceive(player.$artwork) { image in
            guard let image else {
                if player.current == nil { palette = .standard }
                return
            }
            Task.detached(priority: .userInitiated) {
                let p = Palette.from(image)
                await MainActor.run { palette = p }
            }
        }
        .sheet(item: $model.sheet) { sheet in
            sheetContent(sheet)
                .environment(\.palette, palette)
                .tint(palette.bright)
                .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: Sheet) -> some View {
        switch sheet {
        case .library: LibraryView()
        case .queue: QueueView()
        case .actions: ActionsView()
        case .settings: SettingsView()
        case .setup: SetupView()
        case .whatsNew: WhatsNewView()
        }
    }
}

/// "Added to your favorites": gone after two seconds.
struct NoticeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if let text = model.notice {
                Text(text)
                    .type(16, .semibold)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 46)
                    .background(Capsule().fill(.regularMaterial))
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.notice)
        .allowsHitTesting(false)
    }
}

/// The song and the microphone at the foot of every other screen.
struct MiniPlayer: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    /// The keyboard is up and needs the room.
    @State private var typing = false

    var body: some View {
        VStack(spacing: 0) { if !typing { bar } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            if let t = player.current {
                Button { model.sheet = nil } label: {
                    HStack(spacing: 12) {
                        CoverView(id: t.coverID, symbol: t.kind.symbol, corner: 8).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.known ? t.title : "…").type(16, .semibold).lineLimit(1)
                            Text(t.artist).type(13).foregroundColor(.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .accessibilityHint("Back to the player")
                RoundButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", label: player.isPlaying ? "Pause" : "Play", size: 46, action: player.toggle)
            } else {
                Text("What would you like to hear?").type(16, .semibold).foregroundColor(.secondaryText)
                Spacer()
            }
            Button {
                model.sheet = nil
                model.talk.begin()
            } label: {
                Image(systemName: "mic.fill").font(.system(size: 21, weight: .semibold)).foregroundColor(.white)
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(LinearGradient.brand))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Talk to the DJ")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 0.5) }
        .overlay(alignment: .top) { NoticeView().offset(y: -58) }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
