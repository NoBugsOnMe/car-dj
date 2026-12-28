import SwiftUI

/// A part of a list being loaded page by page.
@MainActor
final class Pages: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var total = 0
    @Published private(set) var loading = false
    @Published private(set) var problem: AppError?

    private let size = 80
    private var task: Task<Void, Never>?
    private var load: ((Int, Int) async throws -> Page)?

    func start(_ load: @escaping (Int, Int) async throws -> Page) {
        task?.cancel()
        self.load = load
        items = []
        total = 0
        loading = false
        problem = nil
        next()
    }

    func next() {
        guard !loading, let load, items.isEmpty || items.count < total else { return }
        loading = true
        problem = nil
        let offset = items.count
        task = Task {
            do {
                let page = try await load(offset, size)
                guard !Task.isCancelled else { return }
                let have = Set(items.map(\.id))
                items += page.items.filter { !have.contains($0.id) }
                total = page.items.isEmpty ? items.count : page.total
            } catch {
                guard !Task.isCancelled else { return }
                problem = AppError.from(error)
            }
            loading = false
        }
    }
}

/// All albums, all mixes, …
struct BrowseView: View {
    let kind: Item.Kind
    @EnvironmentObject private var library: Library
    @StateObject private var pages = Pages()
    @State private var filter = ""
    @State private var sort = "name"

    private var asList: Bool { kind == .artist || kind == .station || kind == .recording || kind == .genre }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease").foregroundColor(.secondaryText)
                        TextField("Filter", text: $filter).autocorrectionDisabled().submitLabel(.done)
                        if !filter.isEmpty {
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondaryText) }
                                .accessibilityLabel("Clear")
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(Color.surface))
                    Menu {
                        Picker("Order", selection: $sort) {
                            if kind == .genre {
                                Label("Biggest first", systemImage: "chart.bar.fill").tag("name")
                            } else {
                                Label("By name", systemImage: "textformat.abc").tag("name")
                            }
                            if kind != .genre && kind != .playlist { Label("Recently added", systemImage: "clock").tag("recent") }
                            Label("Surprise me", systemImage: "shuffle").tag("random")
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44).background(Circle().fill(Color.surface))
                    }
                    .accessibilityLabel("Order")
                }
                .padding(.horizontal, 20)
                if asList { list } else { grid }
                footer
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Backdrop())
        .navigationTitle(kind.plural)
        .task(id: filter + "|" + sort) {
            // while typing: wait for a pause
            if !filter.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            if !Task.isCancelled { reload() }
        }
    }

    private func reload() {
        let client = library.client, words = filter.trimmingCharacters(in: .whitespaces), what = kind, order = sort
        pages.start { offset, limit in try await client.browse(what, query: words, sort: order, offset: offset, limit: limit) }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 14, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(pages.items) { item in
                NavigationLink(value: item) { ItemCard(item: item) }
                    .buttonStyle(PressStyle(scale: 0.96))
                    .onAppear { if item.id == pages.items.suffix(12).first?.id { pages.next() } }
            }
        }
        .padding(.horizontal, 20)
    }

    private var list: some View {
        LazyVStack(spacing: 0) {
            ForEach(pages.items) { item in
                NavigationLink(value: item) { ItemRow(item: item) }
                    .buttonStyle(PressStyle(scale: 0.98))
                    .onAppear { if item.id == pages.items.suffix(20).first?.id { pages.next() } }
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var footer: some View {
        if pages.loading {
            ProgressView().padding(24)
        } else if let p = pages.problem {
            Message(symbol: "wifi.exclamationmark", title: p.errorDescription ?? "", action: ("Try again", { pages.next() }))
        } else if pages.items.isEmpty {
            Message(symbol: kind.symbol, title: filter.isEmpty ? "Nothing here yet" : "Nothing matches “\(filter)”")
        }
    }
}

struct ItemRow: View {
    let item: Item

    var body: some View {
        HStack(spacing: 14) {
            CoverView(id: item.cover, symbol: item.kind.symbol, corner: item.kind == .artist ? 28 : 9).frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.semibold)).foregroundColor(.white).lineLimit(2)
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.subheadline).foregroundColor(.secondaryText).lineLimit(1) }
                if let p = item.progress, p > 0 { ProgressLine(value: p).frame(maxWidth: 160) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundColor(.faintText)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// An empty or failed screen that says what is going on.
struct Message: View {
    let symbol: String
    let title: String
    var action: (String, @MainActor () -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundColor(.faintText)
            Text(title).font(.body).foregroundColor(.secondaryText).multilineTextAlignment(.center)
            if let action {
                Button(action: action.1) { Chip(title: action.0, prominent: true) }.buttonStyle(PressStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(36)
    }
}

/// Everything that matches, by kind.
struct SearchView: View {
    let query: String
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var model: AppModel
    @State private var sections: [SearchSection] = []
    @State private var searching = true
    @State private var problem: AppError?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                // the DJ understands more than titles
                Button {
                    model.sheet = nil
                    model.ask(query, source: "text")
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "waveform").font(.system(size: 18, weight: .bold)).foregroundColor(.white)
                            .frame(width: 44, height: 44).background(Circle().fill(LinearGradient.brand))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ask the DJ").font(.body.weight(.semibold))
                            Text("“\(query)”").font(.subheadline).foregroundColor(.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(.white)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.surface))
                    .padding(.horizontal, 20)
                }
                .buttonStyle(PressStyle(scale: 0.98))
                ForEach(sections.filter { !$0.items.isEmpty || !$0.tracks.isEmpty }) { s in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: s.title)
                        VStack(spacing: 0) {
                            ForEach(s.items) { item in
                                NavigationLink(value: item) { ItemRow(item: item) }.buttonStyle(PressStyle(scale: 0.98))
                            }
                            ForEach(s.tracks) { t in TrackRow(track: t, number: nil) { model.sheet = nil; model.playSong(t) } }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                if searching && sections.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(24)
                } else if let problem {
                    Message(symbol: "wifi.exclamationmark", title: problem.errorDescription ?? "")
                } else if sections.allSatisfy({ $0.items.isEmpty && $0.tracks.isEmpty }) {
                    Message(symbol: "magnifyingglass", title: "Nothing in your library is called that.")
                }
            }
            .padding(.vertical, 14)
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: query) {
            searching = true
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            do {
                let found = try await library.client.search(query)
                guard !Task.isCancelled else { return }
                sections = found
                problem = nil
            } catch {
                guard !Task.isCancelled else { return }
                sections = []
                problem = AppError.from(error)
            }
            searching = false
        }
    }
}

/// A song in a list. Hold it for more.
struct TrackRow: View {
    let track: Track
    let number: Int?
    var showsCover = true
    var showsArtist = true
    let play: @MainActor () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @Environment(\.palette) private var palette

    var body: some View {
        let on = player.current?.id == track.id
        Button(action: play) {
            HStack(spacing: 14) {
                if let number {
                    ZStack {
                        if on {
                            Image(systemName: "speaker.wave.2.fill").font(.system(size: 14, weight: .bold)).foregroundColor(palette.bright)
                        } else {
                            Text("\(number)").type(16, .medium).monospacedDigit().foregroundColor(.secondaryText)
                        }
                    }
                    .frame(width: 30)
                } else if showsCover {
                    CoverView(id: track.coverID, symbol: track.kind.symbol).frame(width: 50, height: 50)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.known ? track.title : "…").font(.body.weight(.medium)).foregroundColor(on ? palette.bright : .white).lineLimit(2)
                    let line = [showsArtist ? track.artist : "", track.part ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !line.isEmpty { Text(line).font(.subheadline).foregroundColor(.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if track.liked { Image(systemName: "heart.fill").font(.system(size: 12)).foregroundColor(palette.bright).accessibilityLabel("Favorite") }
                if track.duration > 0 {
                    Text(Clock.text(track.duration)).type(14).monospacedDigit().foregroundColor(.faintText)
                }
            }
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .contextMenu {
            Button(action: play) { Label("Play", systemImage: "play.fill") }
            Button { model.playNext([track]) } label: { Label("Play next", systemImage: "text.insert") }
            Button {
                player.append([track])
                model.queueEdited()
                model.say("Added to the end")
            } label: { Label("Add to the end", systemImage: "text.append") }
        }
    }
}
