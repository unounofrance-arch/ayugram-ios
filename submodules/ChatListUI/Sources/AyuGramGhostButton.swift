import Foundation
import UIKit
import Display

/// The Ghost Mode icon: a sheet with a wavy hem, drawn in a 30×30 box. Off is an outline with
/// filled eyes, on is a filled sheet with the eyes punched out.
private enum AyuGhostGlyph {
    static let canvas = CGSize(width: 30.0, height: 30.0)
    static let lineWidth: CGFloat = 1.66

    static let eyes = [
        CGRect(x: 11.4, y: 12.2, width: 2.4, height: 3.0),
        CGRect(x: 16.2, y: 12.2, width: 2.4, height: 3.0)
    ]

    /// Outline of the sheet: straight sides, a round head, and a three-tooth hem.
    static var outline: UIBezierPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 8.0, y: 23.5))
        path.addLine(to: CGPoint(x: 8.0, y: 13.5))
        path.addArc(withCenter: CGPoint(x: 15.0, y: 13.5), radius: 7.0, startAngle: .pi, endAngle: 0.0, clockwise: true)
        path.addLine(to: CGPoint(x: 22.0, y: 23.5))
        let hem = [
            CGPoint(x: 19.667, y: 21.5),
            CGPoint(x: 17.333, y: 23.5),
            CGPoint(x: 15.0, y: 21.5),
            CGPoint(x: 12.667, y: 23.5),
            CGPoint(x: 10.333, y: 21.5),
            CGPoint(x: 8.0, y: 23.5)
        ]
        for point in hem {
            path.addLine(to: point)
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        return path
    }

    static func image(filled: Bool) -> UIImage? {
        let image = generateImage(canvas, rotatedContext: { size, context in
            context.clear(CGRect(origin: .zero, size: size))
            context.setStrokeColor(UIColor.black.cgColor)
            context.setFillColor(UIColor.black.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(outline.cgPath)
            if filled {
                context.drawPath(using: .fillStroke)
                // The eyes are holes in the filled sheet.
                context.setBlendMode(.clear)
            } else {
                context.strokePath()
            }
            for eye in eyes {
                context.fillEllipse(in: eye)
            }
        })
        return image?.withRenderingMode(.alwaysTemplate)
    }
}

private let ayuGhostIconOff = AyuGhostGlyph.image(filled: false)
private let ayuGhostIconOn = AyuGhostGlyph.image(filled: true)

func ayuGramGhostButtonIcon(enabled: Bool) -> UIImage {
    (enabled ? ayuGhostIconOn : ayuGhostIconOff) ?? UIImage()
}
