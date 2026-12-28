import SwiftUI

/// Live picture of what is playing: bars or a wave (tap to switch). Falls quietly to rest when paused.
struct Visualizer: View {
    let playing: Bool
    @AppStorage("visualizerStyle") private var style = "bars"
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var phase
    @StateObject private var smooth = Smoother()
    /// Paused, and the bars have come down: stop drawing.
    @State private var resting = true

    var body: some View {
        Group {
            if style == "off" {
                Color.clear
            } else {
                // with Reduce Motion: slower and softer, but still there
                TimelineView(.animation(minimumInterval: AppEnvironment.frame(calm ? 12 : 40), paused: phase != .active || resting)) { timeline in
                    Canvas { ctx, size in
                        let v = smooth.step(target: playing ? AudioTap.shared.levels() : nil, at: timeline.date, calm: calm)
                        if style == "wave" { drawWave(ctx, size, v) } else { drawBars(ctx, size, v) }
                    }
                }
            }
        }
        .task(id: playing) {
            if playing {
                resting = false
            } else {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if !Task.isCancelled { resting = true }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { style = style == "bars" ? "wave" : "bars" }
        .accessibilityElement()
        .accessibilityLabel("Music visualizer, \(style)")
        .accessibilityHint("Double-tap to switch between bars and wave")
        .accessibilityAddTraits(.isButton)
    }

    private var shade: Gradient { Gradient(colors: [palette.bright.opacity(0.55), palette.bright]) }

    private func drawBars(_ ctx: GraphicsContext, _ size: CGSize, _ v: [Float]) {
        let n = CGFloat(v.count), gap: CGFloat = 3
        let w = (size.width - gap * (n - 1)) / n
        var path = Path()
        for (i, x) in v.enumerated() {
            let h = max(3, CGFloat(x) * size.height)
            path.addRoundedRect(in: CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h),
                                cornerSize: CGSize(width: min(w / 2, 3), height: min(w / 2, 3)))
        }
        ctx.fill(path, with: .linearGradient(shade, startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: 0, y: 0)))
    }

    private func drawWave(_ ctx: GraphicsContext, _ size: CGSize, _ v: [Float]) {
        // the spectrum as a smooth hill, mirrored around the middle line
        let mid = size.height / 2
        let pts = v.enumerated().map { i, x in
            CGPoint(x: size.width * CGFloat(i) / CGFloat(max(1, v.count - 1)), y: CGFloat(x) * mid * 0.95)
        }
        func curve(_ sign: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: mid))
            for i in 0..<pts.count {
                let a = i == 0 ? pts[0] : pts[i - 1], b = pts[i]
                let mx = (a.x + b.x) / 2
                p.addCurve(to: CGPoint(x: b.x, y: mid - sign * b.y),
                           control1: CGPoint(x: mx, y: mid - sign * a.y), control2: CGPoint(x: mx, y: mid - sign * b.y))
            }
            p.addLine(to: CGPoint(x: size.width, y: mid))
            return p
        }
        var both = curve(1)
        both.addPath(curve(-1))
        let fill = GraphicsContext.Shading.linearGradient(shade, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        var soft = ctx
        soft.opacity = 0.35
        soft.fill(both, with: fill)
        ctx.stroke(curve(1), with: fill, lineWidth: 2)
        ctx.stroke(curve(-1), with: fill, lineWidth: 2)
    }
}

/// Quick to rise, slow to fall, so bars bounce instead of flickering.
final class Smoother: ObservableObject {
    private var v = [Float](repeating: 0, count: AudioTap.bands)
    private var last = Date.distantPast


    func step(target: [Float]?, at now: Date, calm: Bool) -> [Float] {
        let dt = Float(min(0.1, max(0.001, now.timeIntervalSince(last))))
        last = now
        let fall = powf(calm ? 0.2 : 0.02, dt)          // ~2 % left after a second
        let t = target ?? [Float](repeating: 0, count: v.count)
        for i in 0..<min(v.count, t.count) {
            v[i] = t[i] > v[i] ? v[i] + (t[i] - v[i]) * min(1, dt * (calm ? 4 : 25)) : max(t[i], v[i] * fall)
        }
        return v
    }
}
