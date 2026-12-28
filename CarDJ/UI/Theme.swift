import SwiftUI
import UIKit

extension Color {
    static let brandViolet = Color(red: 0.47, green: 0.25, blue: 0.98)
    static let brandPink = Color(red: 0.96, green: 0.30, blue: 0.56)
    static let brandOrange = Color(red: 1.0, green: 0.64, blue: 0.31)
    /// Cards and rows on the dark background.
    static let surface = Color.white.opacity(0.08)
    static let surfaceStrong = Color.white.opacity(0.14)
    static let secondaryText = Color.white.opacity(0.68)
    static let faintText = Color.white.opacity(0.48)
    /// For buttons next to each other, on the phone and in the car.
    static let buttonHues = [0.76, 0.93, 0.60, 0.05, 0.47, 0.84, 0.13, 0.55]
}

extension LinearGradient {
    /// The microphone and everything that belongs to the DJ.
    static let brand = LinearGradient(colors: [.brandViolet, .brandPink, .brandOrange], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Two colours taken from the cover: a deep one for the background and a bright one for what is active.
struct Palette: Equatable {
    var deep: Color
    var bright: Color

    static let standard = Palette(deep: Color(red: 0.17, green: 0.11, blue: 0.32), bright: Color(red: 0.98, green: 0.46, blue: 0.55))

    /// The strongest hue of the picture, made dark enough to read white text on and bright enough to be seen in the sun.
    static func from(_ image: UIImage) -> Palette {
        let n = 24
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = image.cgImage, let ctx = CGContext(data: &pixels, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                          space: CGColorSpaceCreateDeviceRGB(),
                                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .standard }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        return from(rgba: pixels)
    }

    static func from(rgba pixels: [UInt8]) -> Palette {
        // hue histogram, weighted by how colourful and how bright a pixel is
        var weight = [Double](repeating: 0, count: 24), saturation = weight, x = weight, y = weight
        var brightness = 0.0
        for i in stride(from: 0, to: pixels.count - 3, by: 4) {
            let (h, s, b) = hsb(Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
            brightness += b
            let w = s * s * b
            guard w > 0.01 else { continue }
            let bin = min(23, Int(h * 24))
            weight[bin] += w
            saturation[bin] += w * s
            x[bin] += w * cos(h * 2 * .pi)
            y[bin] += w * sin(h * 2 * .pi)
        }
        func total(_ a: [Double], _ i: Int) -> Double { a[(i + 23) % 24] + a[i] + a[(i + 1) % 24] }
        guard let best = (0..<24).max(by: { total(weight, $0) < total(weight, $1) }), total(weight, best) > Double(pixels.count) / 4 * 0.012 else {
            // a grey cover: stay neutral
            let b = brightness / max(1, Double(pixels.count) / 4)
            return Palette(deep: Color(white: 0.12 + 0.1 * b), bright: Color(white: 0.92))
        }
        var hue = atan2(total(y, best), total(x, best)) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let s = min(1, total(saturation, best) / total(weight, best))
        return Palette(deep: Color(hue: hue, saturation: 0.45 + 0.4 * s, brightness: 0.34),
                       bright: Color(hue: hue, saturation: 0.35 + 0.35 * s, brightness: 1.0))
    }

    static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        guard d > 0, hi > 0 else { return (0, 0, hi) }
        var h: Double
        if hi == r { h = (g - b) / d } else if hi == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
        h /= 6
        if h < 0 { h += 1 }
        return (h, d / hi, hi)
    }
}

/// The colours of what is playing, for every screen.
private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.standard }

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// The dark background, tinted by the cover.
struct Backdrop: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(stops: [.init(color: palette.deep, location: 0), .init(color: palette.deep.opacity(0.55), location: 0.45),
                                   .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: palette)
    }
}

/// Pressing makes things a little smaller: the answer to a touch comes before the answer of the PC.
struct PressStyle: ButtonStyle {
    var scale = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Text in our own sizes that still follows the text size chosen on the iPhone.
private struct ScaledType: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(_ size: CGFloat, _ weight: Font.Weight, _ design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight, design: design)) }
}

extension View {
    func type(_ size: CGFloat, _ weight: Font.Weight = .regular, _ design: Font.Design = .default) -> some View {
        modifier(ScaledType(size, weight, design))
    }
}

/// A round icon button, at least 48 points for a finger in a moving car.
struct RoundButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 48
    var active = false
    let action: @MainActor () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundColor(active ? palette.bright : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.surface))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}

/// A capsule with a symbol and a word or two.
struct Chip: View {
    let title: String
    var symbol: String?
    var prominent = false

    var body: some View {
        HStack(spacing: 7) {
            if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) }
            Text(title).type(16, .semibold).lineLimit(1)
        }
        .foregroundColor(prominent ? .black : .white)
        .padding(.horizontal, 15)
        .frame(minHeight: 42)
        .background(Capsule().fill(prominent ? Color.white : Color.surfaceStrong))
        .contentShape(Capsule())
    }
}
