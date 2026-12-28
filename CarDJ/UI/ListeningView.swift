import SwiftUI

/// Covers the screen while the DJ listens and until it has understood. Tap anywhere to send at once, swipe down or X to cancel.
struct ListeningView: View {
    /// To be seen at all.
    let on: Bool
    @EnvironmentObject private var talk: Talk
    @EnvironmentObject private var settings: Settings
    @Environment(\.verticalSizeClass) private var height
    @State private var example = Self.examples.randomElement() ?? ""
    @State private var drag: CGFloat = 0
    /// Its contents exist while it is shown, and until it has faded away.
    @State private var present = false

    private static let examples = ["a trance mix for the highway", "something like that song, but calmer", "an hour of deep house",
                                   "the album this song is from", "more upbeat", "continue my audiobook", "nineties hip hop",
                                   "skip ahead five minutes", "what is this song?"]

    var body: some View {
        ZStack { if present { screen } }
            .onChange(of: on) { now in
                if now {
                    example = Self.examples.randomElement() ?? ""
                    present = true
                } else {
                    Task {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        if !talk.showing { present = false }
                    }
                }
            }
    }

    private var screen: some View {
        let low = height == .compact
        let content = Group {
            LevelRing(meter: talk.meter, listening: talk.isListening, on: on)
                .frame(width: low ? 210 : 280, height: low ? 210 : 280)
            VStack(spacing: 12) {
                Text(title)
                    .type(low ? 28 : 34, .bold, .rounded)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.6)
                Text(hint)
                    .type(18, .medium)
                    .foregroundColor(.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
        }
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.55)).ignoresSafeArea()
            Group {
                if low { HStack(spacing: 20) { content } } else { VStack(spacing: 34) { content } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            RoundButton(symbol: "xmark", label: "Cancel", size: 56) { talk.cancel() }
                .padding(.leading, 20)
                .padding(.top, 8)
        }
        .contentShape(Rectangle())
        .offset(y: max(0, drag))
        .onTapGesture { talk.finish() }
        .gesture(DragGesture(minimumDistance: 20)
            .onChanged { drag = $0.translation.height * 0.5 }
            .onEnded { v in
                if v.translation.height > 90 { talk.cancel() }
                withAnimation(.spring()) { drag = 0 }
            })
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)

        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { talk.cancel() }
    }

    private var title: String {
        if let h = talk.heard, !h.isEmpty { return talk.isListening ? "“\(h) …”" : "“\(h)”" }
        if talk.isListening { return talk.speaking ? "I'm listening" : "What would you like to hear?" }
        return "Got it"
    }

    private var hint: String {
        guard talk.isListening else { return "One moment…" }
        if talk.holding { return "Let go to send" }
        if talk.speaking { return settings.autoStop ? "Just stop talking when you're done" : "Tap when you're done" }
        return "Try “\(example)”"
    }
}

/// The microphone in a ring of rays that follow the voice; a turning arc while the DJ works.
private struct LevelRing: View {
    let meter: MicMeter
    let listening: Bool
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    @StateObject private var state = Follow()

    /// The level, smoothed.
    private final class Follow: ObservableObject {
        var value = 0.0
        private var last = Date.distantPast

        func step(_ target: Double, _ now: Date) -> Double {
            let dt = min(0.1, max(0.001, now.timeIntervalSince(last)))
            last = now
            value += (target - value) * min(1, dt * (target > value ? 22 : 7))
            return value
        }
    }

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: AppEnvironment.frame(calm ? 15 : 60), paused: !on)) { t in
                Canvas { ctx, size in
                    let v = state.step(listening ? meter.strength : 0, t.date)
                    draw(ctx, size, v, t.date.timeIntervalSinceReferenceDate)
                }
            }
            Circle().fill(LinearGradient.brand).frame(width: 118, height: 118)
                .shadow(color: Color.brandPink.opacity(0.5), radius: 22)
            Image(systemName: listening ? "mic.fill" : "waveform").font(.system(size: 48, weight: .semibold)).foregroundColor(.white)
            if on && !listening { WorkingRing(size: 146) }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ v: Double, _ now: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2), inner = 72.0, room = min(size.width, size.height) / 2 - inner - 4
        let shade = GraphicsContext.Shading.linearGradient(Gradient(colors: [.brandViolet, .brandPink, .brandOrange]),
                                                           startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height))
        if calm {
            var p = Path()
            p.addArc(center: c, radius: inner + room * (0.15 + 0.7 * v), startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            ctx.stroke(p, with: shade, lineWidth: 6)
            return
        }
        var p = Path()
        let n = 72
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            // a few slow waves running around the ring, so it lives even in silence
            let w = 0.5 + 0.5 * sin(a * 3 + now * 2.1) * sin(a * 5 - now * 1.4 + 1)
            let l = room * (0.06 + 0.05 * w + v * (0.35 + 0.55 * w))
            p.move(to: CGPoint(x: c.x + cos(a) * inner, y: c.y + sin(a) * inner))
            p.addLine(to: CGPoint(x: c.x + cos(a) * (inner + l), y: c.y + sin(a) * (inner + l)))
        }
        ctx.stroke(p, with: shade, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
    }
}
