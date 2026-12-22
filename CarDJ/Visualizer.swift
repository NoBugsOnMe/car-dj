import SwiftUI

/// Live spectrum of what's playing: bars or a wave (tap to switch). Falls quietly to rest when paused.
struct Visualizer: View {
    @EnvironmentObject var player: Player
    @AppStorage("visualizerStyle") private var style = "bars"
    @StateObject private var smooth = Smoother()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let v = smooth.step(target: player.isPlaying ? AudioTap.shared.levels() : nil, at: timeline.date)
                if style == "wave" { drawWave(ctx, size, v) } else { drawBars(ctx, size, v) }
            }
        }
        .frame(height: 90)
        .contentShape(Rectangle())
        .onTapGesture { style = style == "bars" ? "wave" : "bars" }
        .accessibilityLabel("Music visualizer, \(style). Tap to switch.")
    }

    private var gradient: Gradient {
        Gradient(colors: [Color(red: 0.45, green: 0.2, blue: 0.95), Color(red: 0.95, green: 0.3, blue: 0.55),
                          Color(red: 1.0, green: 0.65, blue: 0.3)])
    }

    private func drawBars(_ ctx: GraphicsContext, _ size: CGSize, _ v: [Float]) {
        let n = CGFloat(v.count)
        let gap: CGFloat = 3
        let w = (size.width - gap * (n - 1)) / n
        var path = Path()
        for (i, x) in v.enumerated() {
            let h = max(3, CGFloat(x) * size.height)
            let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
            path.addRoundedRect(in: r, cornerSize: CGSize(width: w / 2, height: w / 2))
        }
        ctx.fill(path, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: size.height),
                                              endPoint: CGPoint(x: size.width, y: 0)))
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
        let shade = GraphicsContext.Shading.linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        var c = ctx
        c.opacity = 0.35
        c.fill(both, with: shade)
        ctx.stroke(curve(1), with: shade, lineWidth: 2.5)
        ctx.stroke(curve(-1), with: shade, lineWidth: 2.5)
    }
}

/// Quick to rise, slow to fall, so bars bounce instead of flickering.
final class Smoother: ObservableObject {
    private var v = [Float](repeating: 0, count: AudioTap.bands)
    private var last = Date()

    func step(target: [Float]?, at now: Date) -> [Float] {
        let dt = Float(min(0.1, max(0.001, now.timeIntervalSince(last))))
        last = now
        let fall = powf(0.02, dt)          // ~2 % left after a second
        let t = target ?? [Float](repeating: 0, count: v.count)
        for i in 0..<min(v.count, t.count) {
            v[i] = t[i] > v[i] ? v[i] + (t[i] - v[i]) * min(1, dt * 25) : max(t[i], v[i] * fall)
        }
        return v
    }
}
