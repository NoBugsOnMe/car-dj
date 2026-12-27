import SwiftUI
import WidgetKit

/// A microphone for the lock screen and the home screen: one tap opens Car DJ, listening (cardj://listen).
/// Only in the separate CarDJ-widget.ipa, so that the app itself installs without an extension.
struct TalkEntry: TimelineEntry { let date: Date }

struct TalkProvider: TimelineProvider {
    func placeholder(in context: Context) -> TalkEntry { TalkEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (TalkEntry) -> Void) { completion(TalkEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TalkEntry>) -> Void) {
        completion(Timeline(entries: [TalkEntry(date: .now)], policy: .never))
    }
}

struct TalkWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "mic.fill").font(.system(size: 26, weight: .semibold))
                }
            case .accessoryRectangular:
                HStack(spacing: 10) {
                    Image(systemName: "mic.fill").font(.system(size: 24, weight: .semibold))
                    VStack(alignment: .leading) {
                        Text("Car DJ").font(.headline)
                        Text("Tap and talk").font(.caption)
                    }
                    Spacer(minLength: 0)
                }
            default:
                ZStack {
                    LinearGradient(colors: [Color(red: 0.42, green: 0.2, blue: 0.94), Color(red: 0.94, green: 0.25, blue: 0.55), Color(red: 1, green: 0.63, blue: 0.29)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    VStack(spacing: 10) {
                        Image(systemName: "mic.fill").font(.system(size: 44, weight: .semibold))
                        Text("Talk to the DJ").font(.system(size: 14, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(.white)
                }
            }
        }
        .widgetURL(URL(string: "cardj://listen"))
        .accessibilityLabel("Talk to Car DJ")
    }
}

@main
struct TalkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "talk", provider: TalkProvider()) { _ in TalkWidgetView() }
            .configurationDisplayName("Talk to the DJ")
            .description("Opens Car DJ with the microphone on.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall])
    }
}
