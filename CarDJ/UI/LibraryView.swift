import SwiftUI

/// Buttons to start with, what was left unfinished, and everything in the library.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var connection: Connection
    @State private var query = ""
    @State private var editing = false

    var body: some View {
        NavigationStack {
            Group {
                if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    SearchView(query: query)
                } else {
                    front
                }
            }
            .background(Backdrop())
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { model.sheet = nil }.type(17, .semibold)
                }
            }
            .navigationDestination(for: Item.self) { ItemView(item: $0) }
            .navigationDestination(for: Item.Kind.self) { BrowseView(kind: $0) }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artists, albums, mixes, songs")
            .autocorrectionDisabled()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer() }
        .task { await library.refresh() }
        .sheet(isPresented: $editing) { PresetEditor().preferredColorScheme(.dark) }
    }

    private var front: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let p = connection.problem { OfflineCard(problem: p) }
                if !settings.presets.isEmpty {
                    section("My buttons", action: ("Edit", { editing = true })) { PickGrid(picks: settings.presets) }
                }
                if !library.home.unfinished.isEmpty {
                    section("Continue listening") { CardRow(items: library.home.unfinished, wide: true) }
                }
                section("Quick picks", action: settings.presets.isEmpty ? ("My buttons", { editing = true }) : nil) { PickGrid(picks: library.picks) }
                if !library.recent.isEmpty {
                    section("Ask again") { RecentList(recent: Array(library.recent.prefix(6))) }
                }
                ForEach(library.home.shelves.filter { !$0.items.isEmpty }) { shelf in
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink(value: Item.Kind(rawValue: shelf.id)) { SectionTitle(title: shelf.title, more: "All \(shelf.total.formatted())") }
                            .buttonStyle(PressStyle(scale: 0.98))
                        CardRow(items: shelf.items, wide: false)
                    }
                }
                if let s = library.styles, !s.items.isEmpty, !library.home.shelves.contains(where: { $0.id == Item.Kind.genre.rawValue }) {
                    Styles(page: s)
                }
                if !library.supported {
                    Text("Browsing albums, mixes and books needs a newer DJ on your PC. Asking for them by voice works.")
                        .font(.footnote).foregroundColor(.faintText).padding(.horizontal, 20)
                } else if library.home.shelves.isEmpty && library.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
                }
            }
            .padding(.vertical, 14)
        }
        .refreshable { await library.refresh() }
    }

    private func section<Content: View>(_ title: String, action: (String, () -> Void)? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: title)
                if let action { Button(action.0, action: action.1).type(16, .semibold).padding(.trailing, 20) }
            }
            content()
        }
    }
}

struct SectionTitle: View {
    let title: String
    var more: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(.title2, design: .rounded).weight(.bold)).foregroundColor(.white)
            Spacer()
            if let more {
                HStack(spacing: 4) {
                    Text(more)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                }
                .type(15, .medium)
                .foregroundColor(.secondaryText)
            }
        }
        .padding(.horizontal, 20)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Big buttons for ready-made requests. Hold one to pin it.
struct PickGrid: View {
    let picks: [Pick]
    /// As many as fit when nil.
    var columns: Int?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: Settings
    @ScaledMetric(relativeTo: .body) private var height = 98.0

    var body: some View {
        let grid = columns.map { [GridItem](repeating: GridItem(.flexible(), spacing: 10), count: $0) } ?? [GridItem(.adaptive(minimum: 150), spacing: 10)]
        LazyVGrid(columns: grid, spacing: 10) {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, pick in
                Button {
                    model.sheet = nil
                    model.ask(pick.text, source: "pick")
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Image(systemName: UIImage(systemName: pick.symbol) == nil ? "music.note" : pick.symbol)
                            .font(.system(size: 21, weight: .semibold))
                            .frame(height: 24)
                        Spacer(minLength: 4)
                        Text(pick.title).type(17, .bold, .rounded).lineLimit(pick.subtitle.isEmpty ? 2 : 1).minimumScaleFactor(0.75)
                        if !pick.subtitle.isEmpty { Text(pick.subtitle).type(13).foregroundColor(.white.opacity(0.75)).lineLimit(1) }
                    }
                    .multilineTextAlignment(.leading)
                    .foregroundColor(.white)
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: height)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Self.colour(i)))
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressStyle(scale: 0.96))
                .contextMenu {
                    Button { settings.togglePin(pick) } label: {
                        Label(settings.isPinned(pick.text) ? "Remove from my buttons" : "Add to my buttons",
                              systemImage: settings.isPinned(pick.text) ? "pin.slash" : "pin")
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint("Asks the DJ for \(pick.text)")
            }
        }
        .padding(.horizontal, 20)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    private static func colour(_ i: Int) -> LinearGradient {
        let hues = [0.76, 0.93, 0.60, 0.05, 0.47, 0.84, 0.13, 0.55]
        let h = hues[i % hues.count]
        return LinearGradient(colors: [Color(hue: h, saturation: 0.62, brightness: 0.62), Color(hue: h + 0.04 > 1 ? h - 0.04 : h + 0.04, saturation: 0.72, brightness: 0.4)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct RecentList: View {
    let recent: [Recent]
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: Settings

    var body: some View {
        VStack(spacing: 0) {
            ForEach(recent) { r in
                HStack(spacing: 0) {
                    Button {
                        model.sheet = nil
                        model.ask(r.text, source: "pick")
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 15, weight: .semibold)).foregroundColor(.secondaryText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(.body.weight(.medium)).lineLimit(2)
                                if !r.ago.isEmpty { Text(r.ago).font(.footnote).foregroundColor(.secondaryText).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.98))
                    let pinned = settings.isPinned(r.text)
                    Button { settings.togglePin(Pick(title: r.name, symbol: "star.fill", text: r.text)) } label: {
                        Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 16, weight: .semibold))
                            .foregroundColor(pinned ? .white : .faintText)
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(pinned ? "Remove from my buttons" : "Add to my buttons")
                }
                if r.id != recent.last?.id { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 34) }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.surface))
        .padding(.horizontal, 20)
    }
}

/// A shelf that scrolls sideways.
struct CardRow: View {
    let items: [Item]
    let wide: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in
                    NavigationLink(value: item) { ItemCard(item: item).frame(width: wide ? 160 : 138) }
                        .buttonStyle(PressStyle(scale: 0.96))
                }
            }
            .padding(.horizontal, 20)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// The biggest genres in two rows that scroll together.
private struct Styles: View {
    let page: Page

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Item.Kind.genre) { SectionTitle(title: Item.Kind.genre.plural, more: "All \(page.total.formatted())") }
                .buttonStyle(PressStyle(scale: 0.98))
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(page.items.enumerated().filter { $0.offset % 2 == row }.map(\.element)) { item in
                                NavigationLink(value: item) { Chip(title: item.title) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .buttonStyle(PressStyle())
        }
    }
}

struct ItemCard: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(id: item.cover, size: .card, symbol: item.kind.symbol, corner: item.kind == .artist ? 80 : 14)
                .overlay(alignment: .bottom) {
                    if let p = item.progress, p > 0 { ProgressLine(value: p).padding(10) }
                }
            Text(item.title).type(15, .semibold).foregroundColor(.white).lineLimit(2).multilineTextAlignment(.leading)
            if !item.subtitle.isEmpty {
                Text(item.shortSubtitle).type(13).foregroundColor(.secondaryText).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ProgressLine: View {
    let value: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.55))
                Capsule().fill(Color.white).frame(width: max(5, g.size.width * min(1, value)))
            }
        }
        .frame(height: 5)
        .accessibilityLabel("\(Int(value * 100)) percent heard")
    }
}

/// Home can't be reached: say it, and offer the songs on the phone.
struct OfflineCard: View {
    let problem: AppError
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: Connection
    @State private var saved = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(problem.errorDescription ?? "", systemImage: "wifi.exclamationmark").font(.body.weight(.semibold))
            HStack(spacing: 8) {
                if saved > 0 {
                    Button {
                        model.sheet = nil
                        model.playSaved()
                    } label: { Chip(title: "Play \(saved) songs", symbol: "iphone", prominent: true) }
                }
                Button { Task { await connection.check() } } label: { Chip(title: connection.checking ? "Checking…" : "Check again", symbol: "arrow.clockwise") }
            }
            .buttonStyle(PressStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.brandOrange.opacity(0.22)))
        .padding(.horizontal, 20)
        .task { saved = await model.player.songs.saved().count }
    }
}

/// The listener's own buttons: make, change, reorder, remove.
struct PresetEditor: View {
    @EnvironmentObject private var settings: Settings
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var symbol = Self.symbols[0]
    /// The button being changed; nil: a new one.
    @State private var changing: Pick?

    private static let symbols = ["star.fill", "car.fill", "bolt.fill", "leaf.fill", "moon.stars.fill", "sun.max.fill", "flame.fill", "book.fill", "headphones", "guitars.fill"]

    var body: some View {
        NavigationStack {
            List {
                form
                if !settings.presets.isEmpty { mine }
                if !library.recent.isEmpty { asked }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("My buttons")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private var form: some View {
        Section {
            TextField("What to ask, for example “deep house for an hour”", text: $text)
            TextField("Name on the button (optional)", text: $title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.symbols + (Self.symbols.contains(symbol) ? [] : [symbol]), id: \.self) { s in
                        Button { symbol = s } label: {
                            Image(systemName: s).font(.system(size: 18)).frame(width: 44, height: 44)
                                .background(Circle().fill(symbol == s ? Color.surfaceStrong : .clear))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(symbol == s ? .isSelected : [])
                    }
                }
            }
            Button(changing == nil ? "Add button" : "Save", action: save)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            if changing != nil { Button("Cancel", role: .cancel) { edit(nil) } }
        } header: { Text(changing == nil ? "New button" : "Change button") }
    }

    private var mine: some View {
        Section {
            ForEach(settings.presets) { p in
                HStack(spacing: 14) {
                    Image(systemName: p.symbol).frame(width: 26)
                    VStack(alignment: .leading) {
                        Text(p.title)
                        if p.title != p.text { Text(p.text).font(.footnote).foregroundColor(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Button { edit(p) } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Change \(p.title)")
                }
                .frame(minHeight: 44)
            }
            .onMove { settings.presets.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { settings.presets.remove(atOffsets: $0) }
        } header: { Text("My buttons") } footer: { Text("Drag to reorder. You can also pin a request with the pin next to it, or by holding a quick pick.") }
    }

    private var asked: some View {
        Section {
            ForEach(library.recent.filter { !settings.isPinned($0.text) }.prefix(8)) { r in
                Button { settings.togglePin(Pick(title: r.name, symbol: "star.fill", text: r.text)) } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(r.name)
                            if !r.ago.isEmpty { Text(r.ago).font(.footnote).foregroundColor(.secondary) }
                        }
                    } icon: { Image(systemName: "plus.circle.fill") }
                    .foregroundColor(.primary)
                }
            }
        } header: { Text("From what you asked for") }
    }

    private func edit(_ p: Pick?) {
        changing = p
        text = p?.text ?? ""
        title = p.map { $0.title == $0.text ? "" : $0.title } ?? ""
        symbol = p?.symbol ?? Self.symbols[0]
    }

    private func save() {
        let words = text.trimmingCharacters(in: .whitespaces), name = title.trimmingCharacters(in: .whitespaces)
        let new = Pick(title: name.isEmpty ? words : name, symbol: symbol, text: words)
        if let old = changing, let i = settings.presets.firstIndex(of: old) {
            settings.presets[i] = new
        } else if !settings.presets.contains(new) {
            settings.presets.append(new)
        }
        edit(nil)
    }
}
