import CarPlay
import SwiftUI

/// Pictures for the car's screen, drawn here: tiles like the phone's buttons, covers in the right size, and what moves while the
/// DJ listens. CarPlay itself only takes finished pictures.
@MainActor
enum CarPictures {
    /// Pixels per point of the car's display.
    static var scale: CGFloat = 2 { didSet { if scale != oldValue { tiles = [:] } } }
    private static var tiles: [String: UIImage] = [:]

    // MARK: for the lists

    static func tile(_ symbol: String, _ colour: CarColour) -> UIImage {
        let key = "\(symbol) \(colour)"
        if let ready = tiles[key] { return ready }
        let side = CPListItem.maximumImageSize.width
        let image = draw(side, scale) { c, r in
            UIBezierPath(roundedRect: r, cornerRadius: side * 0.2).addClip()
            fill(c, r, colours(colour))
            sign(symbol, side * 0.42, r)
        }
        tiles[key] = image
        return image
    }

    static func cover(_ image: UIImage) -> UIImage {
        let side = CPListItem.maximumImageSize.width
        return draw(side, scale) { _, r in
            UIBezierPath(roundedRect: r, cornerRadius: side * 0.14).addClip()
            let k: CGFloat = max(side / max(1, image.size.width), side / max(1, image.size.height))       // fills the square, as on the phone
            let w: CGFloat = image.size.width * k, h: CGFloat = image.size.height * k
            image.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
    }

    // MARK: pictures that move (150 points at most, one round in 0.3 to 5 seconds)

    static let big: CGFloat = 130

    /// The microphone, and rings that run outwards.
    static let listening = moving(15, 1.5) { c, r, t in
        for k in [CGFloat(t), CGFloat((t + 0.5).truncatingRemainder(dividingBy: 1))] {
            ring(c, r, 40 + k * (r.width / 2 - 43), UIColor(Color.brandPink).withAlphaComponent(0.75 * (1 - k)))
        }
        disc(c, r, "mic.fill")
    }

    /// The DJ at work: an arc that turns.
    static let working = moving(12, 0.9) { c, r, t in
        disc(c, r, "waveform")
        c.setStrokeColor(UIColor(Color.brandOrange).cgColor)
        c.setLineWidth(5)
        c.setLineCap(.round)
        let from = CGFloat(t) * 2 * .pi
        c.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 52, startAngle: from, endAngle: from + 1.8, clockwise: false)
        c.strokePath()
    }

    /// A heart that beats twice and rests, for the greeting.
    static let heart = moving(16, 1.4) { c, r, t in
        func beat(_ at: Double) -> Double { exp(-pow((t - at) / 0.07, 2)) }
        sign("heart.fill", CGFloat(88 + 9 * beat(0.2) + 6 * beat(0.45)), r)
        c.setBlendMode(.sourceIn)           // the colours only where the heart is
        fill(c, r, brand)
    }

    // MARK: drawing

    private static let brand = [Color.brandViolet, .brandPink, .brandOrange].map { UIColor($0) }

    private static func colours(_ c: CarColour) -> [UIColor] {
        switch c {
        case .brand: return brand
        case .grey: return [UIColor(white: 0.46, alpha: 1), UIColor(white: 0.28, alpha: 1)]
        case .hue(let h):
            return [UIColor(hue: h, saturation: 0.62, brightness: 0.62, alpha: 1),
                    UIColor(hue: h + 0.04 > 1 ? h - 0.04 : h + 0.04, saturation: 0.72, brightness: 0.4, alpha: 1)]
        }
    }

    private static func draw(_ side: CGFloat, _ scale: CGFloat, _ contents: (CGContext, CGRect) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let size = CGSize(width: max(1, side), height: max(1, side))
        return UIGraphicsImageRenderer(size: size, format: format).image { contents($0.cgContext, CGRect(origin: .zero, size: size)) }
    }

    /// `frame` draws the picture at a moment between 0 and 1 of a round.
    private static func moving(_ frames: Int, _ seconds: Double, _ frame: (CGContext, CGRect, Double) -> Void) -> UIImage {
        let all = (0..<frames).map { i in draw(big, 2) { c, r in frame(c, r, Double(i) / Double(frames)) } }
        return UIImage.animatedImage(with: all, duration: seconds) ?? all[0]
    }

    private static func fill(_ c: CGContext, _ r: CGRect, _ colours: [UIColor]) {
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours.map(\.cgColor) as CFArray, locations: nil) else { return }
        c.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// A white symbol in the middle. (The DJ may send names that this iOS doesn't know.)
    private static func sign(_ name: String, _ points: CGFloat, _ r: CGRect) {
        let size = UIImage.SymbolConfiguration(pointSize: points, weight: .semibold)
        guard let s = (UIImage(systemName: name, withConfiguration: size) ?? UIImage(systemName: "music.note", withConfiguration: size))?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
        s.draw(at: CGPoint(x: r.midX - s.size.width / 2, y: r.midY - s.size.height / 2))
    }

    private static func ring(_ c: CGContext, _ r: CGRect, _ radius: CGFloat, _ colour: UIColor) {
        c.setStrokeColor(colour.cgColor)
        c.setLineWidth(4)
        c.strokeEllipse(in: CGRect(x: r.midX - radius, y: r.midY - radius, width: radius * 2, height: radius * 2))
    }

    private static func disc(_ c: CGContext, _ r: CGRect, _ symbol: String) {
        let d = CGRect(x: r.midX - 38, y: r.midY - 38, width: 76, height: 76)
        c.saveGState()
        c.addEllipse(in: d)
        c.clip()
        fill(c, d, brand)
        c.restoreGState()
        sign(symbol, 32, r)
    }
}
