import SwiftUI

/// What was played, what is on, and what comes next.
struct QueueView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @State private var naming = false
    @State private var name = ""
    @State private var showPlayed = false

    var body: some View {
        NavigationStack {
            Group {
                if player.current == nil {
                    Message(symbol: "music.note.list", title: "Nothing in the queue. Ask the DJ for something.")
                        .frame(maxHeight: .infinity)
                } else {
                    list
                }
            }
            .background(Backdrop())
            .navigationTitle("Up next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { model.player.shuffleUpcoming(); model.queueEdited() } label: { Label("Shuffle what's next", systemImage: "shuffle") }
                        Button { naming = true } label: { Label("Save as playlist", systemImage: "music.note.list") }
                        Button(role: .destructive) {
                            player.removeUpcoming()
                            model.queueEdited()
                        } label: { Label("Remove what's next", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle").font(.system(size: 20)) }
                        .disabled(player.current == nil)
                        .accessibilityLabel("Queue options")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { model.sheet = nil }.font(.system(size: 17, weight: .semibold))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer() }
        .alert("Save as playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { model.ask("save this mix as \(n)", source: "text") }
                name = ""
            }
            Button("Cancel", role: .cancel) { name = "" }
        } message: { Text("The songs of this mix, as a playlist in Navidrome.") }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            List {
                if !player.queue.played.isEmpty {
                    Section {
                        if showPlayed { ForEach(Array(player.queue.played)) { row($0, faded: true) } }
                    } header: {
                        Button { withAnimation { showPlayed.toggle() } } label: {
                            HStack {
                                Text("Played")
                                Text("\(player.queue.played.count)").foregroundColor(.faintText)
                                Spacer()
                                Image(systemName: "chevron.down").rotationEffect(.degrees(showPlayed ? 0 : -90))
                            }
                            .font(.system(size: 15, weight: .semibold)).foregroundColor(.secondaryText).textCase(nil)
                            .contentShape(Rectangle())
                        }
                    }
                }
                if let e = player.queue.current {
                    Section { row(e, faded: false).id("now") } header: { title("Now playing") }
                }
                Section {
                    ForEach(Array(player.queue.upcoming)) { e in
                        row(e, faded: false)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { remove(e) } label: { Label("Remove", systemImage: "trash") }
                            }
                    }
                    .onMove { from, to in
                        player.moveUpcoming(from: from, to: to)
                        model.queueEdited()
                    }
                    if player.queue.upcoming.isEmpty {
                        Text(player.long ? "Nothing after this." : "The DJ adds more as you listen.").foregroundColor(.secondaryText).listRowBackground(Color.clear)
                    }
                } header: {
                    title(player.queue.upcoming.isEmpty ? "Next" : "Next · \(player.queue.upcoming.count) · \(length)")
                } footer: {
                    if player.queue.upcoming.count > 1 { Text("Hold a song to move it, swipe to remove it.").foregroundColor(.faintText) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear { scroll.scrollTo("now", anchor: .top) }
        }
    }

    private var length: String { Clock.length(player.queue.upcoming.reduce(0) { $0 + $1.track.duration }) }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 15, weight: .semibold)).foregroundColor(.secondaryText).textCase(nil)
    }

    private func row(_ e: PlayQueue.Entry, faded: Bool) -> some View {
        TrackRow(track: e.track, number: nil) {
            guard let i = player.queue.entries.firstIndex(where: { $0.id == e.id }) else { return }
            if i == player.queue.index { player.toggle() } else { player.play(at: i) }
        }
        .opacity(faded ? 0.55 : 1)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Color.white.opacity(0.08))
        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 16))
    }

    private func remove(_ e: PlayQueue.Entry) {
        player.remove([e.id])
        model.queueEdited()
    }
}
