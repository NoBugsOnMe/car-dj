import SwiftUI

/// A cover. Until it has arrived (or when there is none) a coloured tile with a symbol, always the same for the same thing.
struct CoverView: View {
    let id: String?
    var size = CoverStore.Size.row
    var symbol = "music.note"
    var corner: CGFloat = 8

    @EnvironmentObject private var settings: Settings
    @State private var image: UIImage?
    @State private var shown: String?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = image ?? id.flatMap({ CoverStore.shared.ready($0, size) }) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Placeholder(seed: id ?? symbol, symbol: symbol)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5))
            .task(id: id) {
                guard let id else {
                    image = nil
                    return
                }
                if shown != id { image = nil }
                shown = id
                let loaded = await CoverStore.shared.image(id, size, from: Subsonic(settings: settings))
                if !Task.isCancelled { image = loaded }
            }
            .accessibilityHidden(true)
    }

    struct Placeholder: View {
        let seed: String
        let symbol: String

        var body: some View {
            let hue = Double(Self.hash(seed) % 360) / 360
            GeometryReader { g in
                ZStack {
                    LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.55),
                                            Color(hue: (hue + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: 0.26)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: symbol)
                        .font(.system(size: g.size.width * 0.36, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                }
            }
        }

        /// Swift's own hash changes with every start of the app.
        nonisolated static func hash(_ s: String) -> UInt64 { s.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } }
    }
}

extension Track.Kind {
    var symbol: String {
        switch self {
        case .song: return "music.note"
        case .mix: return "record.circle"
        case .spoken: return "book.fill"
        case .stream: return "antenna.radiowaves.left.and.right"
        case .recording: return "waveform"
        }
    }
}
