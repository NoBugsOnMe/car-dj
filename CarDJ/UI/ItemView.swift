import SwiftUI

/// One album, artist, mix, book …: what it is, Play, and what is in it.
struct ItemView: View {
    let item: Item
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @Environment(\.verticalSizeClass) private var height
    @State private var detail: ItemDetail?
    @State private var problem: AppError?

    private var shown: Item { detail?.item ?? item }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                header
                if let d = detail {
                    if !d.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionTitle(title: item.kind.parts)
                            CardRow(items: d.albums, wide: false)
                        }
                    }
                    if !d.tracks.isEmpty { tracks(d.tracks) }
                    if d.tracks.isEmpty && d.albums.isEmpty { Message(symbol: item.kind.symbol, title: "There is nothing in here.") }
                } else if let problem {
                    Message(symbol: "wifi.exclamationmark", title: problem.errorDescription ?? "", action: ("Try again", { Task { await load() } }))
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(30)
                }
            }
            .padding(.vertical, 14)
        }
        .background(Backdrop())
        .navigationTitle(shown.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        problem = nil
        do { detail = try await library.client.detail(item) } catch { if !Task.isCancelled { problem = AppError.from(error) } }
    }

    private var header: some View {
        let side: CGFloat = height == .compact ? 130 : 200
        return VStack(spacing: 16) {
            CoverView(id: shown.cover, size: .card, symbol: shown.kind.symbol, corner: shown.kind == .artist ? side / 2 : 18)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
            VStack(spacing: 5) {
                Text(shown.title).font(.system(.title, design: .rounded).weight(.bold)).multilineTextAlignment(.center).lineLimit(4)
                Text(line).font(.subheadline).foregroundColor(.secondaryText).multilineTextAlignment(.center)
                if let p = shown.progress, p > 0 { ProgressLine(value: p).frame(width: 180).padding(.top, 6) }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                if shown.isLong, let p = shown.progress, p > 0.005, p < 0.985 {
                    big("Continue", "play.fill", strong: true) { model.play(shown) }
                    big("Start over", "arrow.counterclockwise", strong: false) { model.play(shown, restart: true) }
                } else if shown.isLong {
                    big("Play", "play.fill", strong: true) { model.play(shown, restart: true) }
                } else {
                    big("Play", "play.fill", strong: true) { model.play(shown) }
                    big("Shuffle", "shuffle", strong: false) { model.play(shown, shuffle: true) }
                }
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }

    private var line: String {
        if !shown.subtitle.isEmpty { return shown.subtitle }
        return [shown.count.map { "\($0) tracks" } ?? "", shown.duration.map { Clock.length($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func big(_ title: String, _ symbol: String, strong: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Button {
            model.sheet = nil
            action()
        } label: {
            Label(title, systemImage: symbol)
                .type(18, .bold, .rounded)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(strong ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Capsule().fill(strong ? Color.white : Color.surfaceStrong))
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// The order means something: numbers instead of covers.
    private var inOrder: Bool { [Item.Kind.album, .mix, .spoken, .recording].contains(item.kind) }

    private func tracks(_ list: [Track]) -> some View {
        let oneArtist = item.kind == .album && Set(list.map(\.artist)).count == 1
        return VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title: item.kind == .artist ? "Songs" : item.kind == .spoken ? "Parts" : "Tracks")
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                    TrackRow(track: t, number: inOrder ? i + 1 : nil, showsArtist: !oneArtist) {
                        model.sheet = nil
                        model.play(shown, track: t.id)
                    }
                    if i < list.count - 1 { Divider().overlay(Color.white.opacity(0.07)) }
                }
            }
            .padding(.horizontal, 20)
        }
    }
}
