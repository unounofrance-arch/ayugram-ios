import SGSimpleSettings
import UIKit

// The AyuGram app badge: a capsule with the brand mark, drawn per style. Everything here is
// pure Core Graphics so the notification service and the app render the same picture.

/// The brand mark: two overlapping blades, one in the foreground colour, one in the secondary.
private func ayuPlane(_ rect: CGRect, foreground: UIColor, secondary: UIColor) {
    let blades: [(points: [(CGFloat, CGFloat)], color: UIColor)] = [
        ([(0.02, 0.65), (0.43, 0.02), (0.45, 0.02), (0.31, 0.65)], foreground),
        ([(0.36, 0.69), (0.46, 0.30), (0.48, 0.28), (0.48, 0.98)], foreground),
        ([(0.56, 0.02), (0.59, 0.02), (0.99, 0.65), (0.72, 0.65)], secondary),
        ([(0.54, 0.28), (0.57, 0.31), (0.68, 0.69), (0.54, 0.98)], secondary)
    ]
    for blade in blades {
        let path = UIBezierPath()
        for (index, point) in blade.points.enumerated() {
            let target = CGPoint(x: rect.minX + point.0 * rect.width, y: rect.minY + point.1 * rect.height)
            if index == 0 {
                path.move(to: target)
            } else {
                path.addLine(to: target)
            }
        }
        path.close()
        blade.color.setFill()
        path.fill()
    }
}

/// The owner seal: a 32-point star with the mark inside.
public func ayuGramOwnerBadgeImage() -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { _ in
        let seal = UIBezierPath()
        for index in 0 ..< 32 {
            let angle = CGFloat(index) * .pi / 16 - .pi / 2
            let radius: CGFloat = index % 2 == 0 ? 10.8 : 9.6
            let point = CGPoint(x: 11 + cos(angle) * radius, y: 11 + sin(angle) * radius)
            if index == 0 {
                seal.move(to: point)
            } else {
                seal.addLine(to: point)
            }
        }
        seal.close()
        UIColor(red: 0.56, green: 0.38, blue: 0.95, alpha: 1).setFill()
        seal.fill()
        ayuPlane(CGRect(x: 4.5, y: 4.2, width: 13, height: 13), foreground: .white, secondary: UIColor(red: 0.85, green: 0.77, blue: 1, alpha: 1))
    }
}

private func ayuColor(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> UIColor {
    UIColor(red: red, green: green, blue: blue, alpha: alpha)
}

/// One badge palette: the capsule gradient, the mark colours, the text colour, and an optional
/// speckle layer drawn under the mark.
private struct AyuBadgeStyle {
    var colors: [UIColor]
    var foreground: UIColor
    var secondary: UIColor
    var text: UIColor
    var watermark: CGFloat
    var dots: [UIColor]
    var dotRadius: ClosedRange<CGFloat>
    var dotCount: Int
    var glow: UIColor?
}

private func ayuBadgeStyle(_ name: String) -> AyuBadgeStyle {
    switch name {
    case "SkyAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.25, 0.42, 0.97), ayuColor(0.36, 0.62, 1.0)], foreground: .white, secondary: ayuColor(0.80, 0.88, 1), text: .white, watermark: 0.12, dots: [], dotRadius: 0 ... 0, dotCount: 0, glow: ayuColor(1, 1, 1, 0.22))
    case "NightAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.04, 0.05, 0.18), ayuColor(0.10, 0.12, 0.32)], foreground: ayuColor(0.64, 0.52, 1), secondary: ayuColor(1, 0.56, 0.82), text: .white, watermark: 0, dots: [ayuColor(1, 1, 1, 0.75), ayuColor(1, 0.60, 0.85, 0.8), ayuColor(0.65, 0.60, 1, 0.8)], dotRadius: 0.3 ... 0.7, dotCount: 34, glow: nil)
    case "TitaniumAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.03, 0.03, 0.04), ayuColor(0.20, 0.20, 0.22), ayuColor(0.07, 0.07, 0.08)], foreground: ayuColor(0.62, 0.62, 0.64), secondary: ayuColor(0.42, 0.42, 0.45), text: ayuColor(0.86, 0.86, 0.88), watermark: 0, dots: [], dotRadius: 0 ... 0, dotCount: 0, glow: ayuColor(1, 1, 1, 0.08))
    case "ProAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.44, 0.24, 0.98), ayuColor(0.70, 0.30, 0.62), ayuColor(0.96, 0.42, 0.20)], foreground: .white, secondary: ayuColor(1, 0.86, 0.76), text: .white, watermark: 0.12, dots: [], dotRadius: 0 ... 0, dotCount: 0, glow: nil)
    case "DayAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(1, 0.91, 0.95), ayuColor(0.89, 0.88, 1)], foreground: ayuColor(0.60, 0.40, 0.98), secondary: ayuColor(1, 0.45, 0.62), text: ayuColor(0.45, 0.30, 0.92), watermark: 0, dots: [], dotRadius: 0 ... 0, dotCount: 0, glow: ayuColor(1, 1, 1, 0.5))
    case "DuckyAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.02, 0.02, 0.02), ayuColor(0.08, 0.05, 0.03)], foreground: ayuColor(1, 0.85, 0.22), secondary: ayuColor(1, 0.60, 0.10), text: .white, watermark: 0, dots: [ayuColor(0.62, 0.32, 0.10, 0.85), ayuColor(0.45, 0.22, 0.08, 0.85)], dotRadius: 0.5 ... 1.1, dotCount: 26, glow: nil)
    case "SparklingAppBadge":
        return AyuBadgeStyle(colors: [ayuColor(0.08, 0.08, 0.40), ayuColor(0.20, 0.18, 0.72), ayuColor(0.08, 0.08, 0.40)], foreground: ayuColor(0.56, 0.58, 1), secondary: ayuColor(0.82, 0.82, 1), text: .white, watermark: 0, dots: [ayuColor(1, 1, 1, 0.85), ayuColor(0.75, 0.80, 1, 0.8)], dotRadius: 0.3 ... 0.8, dotCount: 30, glow: ayuColor(0.55, 0.55, 1, 0.35))
    default:
        // The default badge follows the selected app icon.
        let base: UIColor
        switch AyuGramIconSettings.selectedName ?? UIApplication.shared.alternateIconName {
        case "AyuRed":
            base = ayuColor(0.91, 0.15, 0.17)
        case "AyuPurple":
            base = ayuColor(0.50, 0.25, 0.96)
        default:
            base = ayuColor(0.19, 0.15, 0.28)
        }
        return AyuBadgeStyle(colors: [base, base], foreground: .white, secondary: ayuColor(0.83, 0.73, 1), text: .white, watermark: 0.2, dots: [], dotRadius: 0 ... 0, dotCount: 0, glow: nil)
    }
}

public let ayuGramAppBadgeStyles: [(name: String, title: String)] = [
    ("Components/AppBadge", "Default"),
    ("SkyAppBadge", "Sky"),
    ("NightAppBadge", "Night"),
    ("TitaniumAppBadge", "Titanium"),
    ("ProAppBadge", "Pro"),
    ("DayAppBadge", "Day"),
    ("DuckyAppBadge", "Ducky"),
    ("SparklingAppBadge", "Sparkling")
]

/// Swiftgram's own badges ship as images; their stored name carries this prefix.
public let swiftgramAppBadgePrefix = "SG:"

/// Loads a bundled image by asset name. The app window installs it.
public var ayuGramBundleImageLoader: ((String) -> UIImage?)?

public let swiftgramAppBadgeStyles: [(name: String, title: String)] = [
    ("SG:Components/AppBadge", "Default"),
    ("SG:SkyAppBadge", "Sky"),
    ("SG:NightAppBadge", "Night"),
    ("SG:TitaniumAppBadge", "Titanium"),
    ("SG:ProAppBadge", "Pro"),
    ("SG:DayAppBadge", "Day"),
    ("SG:DuckyAppBadge", "Ducky"),
    ("SG:SparklingAppBadge", "Sparkling")
]

/// A linear pseudo-random sequence, so a style's speckles are identical on every render.
private struct AyuSpeckleSeed {
    private var state: UInt32 = 0x41595547

    mutating func next() -> CGFloat {
        state = state &* 1664525 &+ 1013904223
        return CGFloat(state >> 8) / CGFloat(1 << 24)
    }
}

public func ayuGramAppBadgeImage(style: String, scale: CGFloat) -> UIImage {
    if style.hasPrefix(swiftgramAppBadgePrefix), let image = ayuGramBundleImageLoader?(String(style.dropFirst(swiftgramAppBadgePrefix.count))) {
        return image
    }
    let palette = ayuBadgeStyle(style)
    let base = CGSize(width: 108, height: 23)
    let format = UIGraphicsImageRendererFormat.preferred()
    if scale > 0 {
        format.scale = scale
    }
    return UIGraphicsImageRenderer(size: base, format: format).image { renderer in
        let context = renderer.cgContext
        let capsule = UIBezierPath(roundedRect: CGRect(origin: .zero, size: base), cornerRadius: base.height / 2)
        context.saveGState()
        capsule.addClip()
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: palette.colors.map { $0.cgColor } as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: base.width, y: base.height), options: [])
        }
        if let glow = palette.glow, let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [glow.cgColor, glow.withAlphaComponent(0).cgColor] as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: base.height * 0.6), options: [])
        }
        if !palette.dots.isEmpty {
            var seed = AyuSpeckleSeed()
            for index in 0 ..< palette.dotCount {
                let radius = palette.dotRadius.lowerBound + (palette.dotRadius.upperBound - palette.dotRadius.lowerBound) * seed.next()
                let point = CGPoint(x: seed.next() * base.width, y: seed.next() * base.height)
                palette.dots[index % palette.dots.count].setFill()
                UIBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
            }
        }
        if palette.watermark > 0 {
            ayuPlane(CGRect(x: -3, y: -10, width: 116, height: 45), foreground: UIColor.black.withAlphaComponent(palette.watermark), secondary: UIColor.black.withAlphaComponent(palette.watermark * 0.65))
        }
        context.restoreGState()

        ayuPlane(CGRect(x: 7, y: 3, width: 17, height: 17), foreground: palette.foreground, secondary: palette.secondary)
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: palette.text]
        let text = "AYUGRAM" as NSString
        let textSize = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: 28, y: (base.height - textSize.height) / 2), withAttributes: attributes)
    }
}

/// The badge for the style stored in the settings.
func ayuGramAppBadgeImage() -> UIImage {
    ayuGramAppBadgeImage(style: UserDefaults.standard.string(forKey: "customAppBadge") ?? "", scale: 0)
}

public func ayuGramSettingsIcon() -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 29, height: 29)).image { _ in
        UIColor(red: 0.19, green: 0.15, blue: 0.28, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 29, height: 29), cornerRadius: 7).fill()
        ayuPlane(CGRect(x: 5, y: 5, width: 19, height: 19), foreground: .white, secondary: UIColor(red: 0.76, green: 0.65, blue: 1, alpha: 1))
    }
}

/// A sharp, larger settings icon for headers.
public func ayuGramLargeIcon(size: CGFloat) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
        UIColor(red: 0.19, green: 0.15, blue: 0.28, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: size, height: size), cornerRadius: size * 0.24).fill()
        let inset = size * 5.0 / 29.0
        ayuPlane(CGRect(x: inset, y: inset, width: size - inset * 2.0, height: size - inset * 2.0), foreground: .white, secondary: UIColor(red: 0.76, green: 0.65, blue: 1, alpha: 1))
    }
}

/// The member badge: an outlined tile with the mark inside.
public func ayuGramMemberBadgeImage() -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { _ in
        let outline = UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 18, height: 18), cornerRadius: 6)
        UIColor(red: 0.76, green: 0.65, blue: 1, alpha: 1).setStroke()
        outline.lineWidth = 1.2
        outline.stroke()
        ayuPlane(CGRect(x: 5, y: 4.5, width: 12, height: 13), foreground: .white, secondary: UIColor(red: 0.76, green: 0.65, blue: 1, alpha: 1))
    }
}
