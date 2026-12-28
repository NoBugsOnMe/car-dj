import CarPlay

/// A list on the car's screen. Only changes are sent there, and covers come in as they arrive.
@MainActor
final class CarList {
    let template: CPListTemplate

    private let settings: Settings
    private let chosen: @MainActor (CarRow.Action, @escaping () -> Void) -> Void
    private var sections: [CarSection] = []
    private var note = ""
    /// Lines that still need their cover, from the top.
    private var waiting: [(item: CPListItem, cover: String)] = []
    private var loading: Task<Void, Never>?

    init(_ title: String, settings: Settings, chosen: @escaping @MainActor (CarRow.Action, @escaping () -> Void) -> Void) {
        template = CPListTemplate(title: title, sections: [])
        self.settings = settings
        self.chosen = chosen
    }

    /// `note`: what stands there when the list is empty.
    func show(_ new: [CarSection], note: String = "") {
        guard new != sections || note != self.note else { return }
        sections = new
        self.note = note
        waiting = []
        template.emptyViewTitleVariants = note.isEmpty ? [] : [note]
        template.updateSections(new.map { s in
            CPListSection(items: s.rows.map(item), header: s.title, sectionIndexTitle: s.letter)
        })
        loadCovers()
    }

    private func item(_ row: CarRow) -> CPListItem {
        let ready = row.cover.flatMap { CoverStore.shared.ready($0, .row) }
        let item = row.item(picture: ready.map(CarPictures.cover) ?? CarPictures.tile(row.symbol, row.colour), chosen: chosen)
        if ready == nil, let cover = row.cover { waiting.append((item, cover)) }
        return item
    }

    /// Four at a time. What isn't there yet when the list is left comes when it is opened again.
    func loadCovers() {
        loading?.cancel()
        guard !waiting.isEmpty else { return }
        let list = waiting, server = Subsonic(settings: settings)
        loading = Task { [weak self] in
            for start in stride(from: 0, to: list.count, by: 4) {
                let part = list[start..<min(start + 4, list.count)]
                let images = part.map { w in Task { await CoverStore.shared.image(w.cover, .row, from: server) } }
                for (w, image) in zip(part, images) {
                    let image = await image.value
                    guard !Task.isCancelled else { return }
                    if let image { w.item.setImage(CarPictures.cover(image)) }
                }
                self?.waiting = Array(list[part.endIndex...])
            }
        }
    }

    func stopLoading() { loading?.cancel() }
}
