import CoreGraphics
import CoreText
import Foundation

struct MathDrawing {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    private let commands: [Command]

    private enum Command {
        case text(CTLine, CGPoint)
        case rule(CGPoint, CGPoint, CGFloat)

        func translated(x: CGFloat, y: CGFloat) -> Self {
            func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + x, y: point.y + y) }
            switch self {
            case .text(let line, let position): return .text(line, shift(position))
            case .rule(let start, let end, let weight): return .rule(shift(start), shift(end), weight)
            }
        }
    }

    init(_ expression: MathExpression, size: CGFloat) {
        switch expression {
        case .text(let text, let italic):
            let font = CTFontCreateWithName((italic ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var rise: CGFloat = 0
            var fall: CGFloat = 0
            let advance = CTLineGetTypographicBounds(line, &rise, &fall, nil)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let left = ink.isNull ? 0 : min(0, ink.minX)
            width = max(advance, ink.isNull ? 0 : ink.maxX) - left
            ascent = rise
            descent = fall
            commands = [.text(line, CGPoint(x: -left, y: 0))]
        case .row(let parts):
            let boxes = parts.map { Self($0, size: size) }
            var right: CGFloat = 0
            var drawing: [Command] = []
            for box in boxes {
                drawing += box.positioned(x: right, y: 0)
                right += box.width
            }
            width = right
            ascent = boxes.map(\.ascent).max() ?? 0
            descent = boxes.map(\.descent).max() ?? 0
            commands = drawing
        case .fraction(let numerator, let denominator):
            let top = Self(numerator, size: size * 0.82)
            let bottom = Self(denominator, size: size * 0.82)
            let ruleY = size * 0.23
            let weight = max(0.7, size * 0.045)
            let gap = size * 0.11 + weight / 2
            let topY = ruleY + gap + top.descent
            let bottomY = ruleY - gap - bottom.ascent
            let span = max(top.width, bottom.width) + size * 0.28
            width = span
            ascent = topY + top.ascent
            descent = max(0, bottom.descent - bottomY)
            commands = top.positioned(x: (span - top.width) / 2, y: topY)
                + bottom.positioned(x: (span - bottom.width) / 2, y: bottomY)
                + [.rule(CGPoint(x: 0, y: ruleY), CGPoint(x: span, y: ruleY), weight)]
        case .scripts(let base, let lower, let upper):
            let body = Self(base, size: size)
            let sub = lower.map { Self($0, size: size * 0.66) }
            let sup = upper.map { Self($0, size: size * 0.66) }
            let supY = max(size * 0.46, body.ascent - size * 0.25)
            let subY = min(-size * 0.23, size * 0.17 - body.descent)
            let alignedX = body.width + size * 0.05
            width = alignedX + max(sub?.width ?? 0, sup?.width ?? 0)
            ascent = max(body.ascent, sup.map { $0.ascent + supY } ?? 0)
            descent = max(body.descent, sub.map { $0.descent - subY } ?? 0)
            commands = body.commands + (sub?.positioned(x: alignedX, y: subY) ?? [])
                + (sup?.positioned(x: alignedX, y: supY) ?? [])
        case .root(let expression, let index):
            let body = Self(expression, size: size)
            let ordinal = index.map { Self($0, size: size * 0.55) }
            let gap = size * 0.08
            let weight = max(0.7, size * 0.045)
            let start = ordinal.map { max(0, $0.width - size * 0.17) } ?? 0
            let left = start + size * 0.61
            let top = body.ascent + gap
            let bottom = -body.descent
            width = left + body.width + gap
            ascent = max(top + weight / 2, ordinal.map { $0.ascent + size * 0.38 } ?? 0)
            descent = body.descent + weight / 2
            let tick = CGPoint(x: start + size * 0.19, y: size * 0.26)
            let corner = CGPoint(x: start + size * 0.35, y: bottom)
            let bar = CGPoint(x: left - gap, y: top)
            commands = (ordinal?.positioned(x: 0, y: size * 0.38) ?? [])
                + body.positioned(x: left, y: 0)
                + [.rule(CGPoint(x: start + gap, y: size * 0.15), tick, weight),
                   .rule(tick, corner, weight), .rule(corner, bar, weight),
                   .rule(bar, CGPoint(x: width, y: top), weight)]
        }
    }

    private func positioned(x: CGFloat, y: CGFloat) -> [Command] {
        commands.map { $0.translated(x: x, y: y) }
    }

    func image(scale: CGFloat, lightInk: Bool, fill: CGColor? = nil) -> CGImage? {
        let pixelsWide = ceil((width + 2) * scale)
        let pixelsHigh = ceil((ascent + descent + 2) * scale)
        guard pixelsWide > 0, pixelsWide <= 4096, pixelsHigh > 0, pixelsHigh <= 4096,
              let context = CGContext(data: nil, width: Int(pixelsWide), height: Int(pixelsHigh),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let fill {
            context.setFillColor(fill)
            context.fill(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 1, y: descent + 1)
        context.textMatrix = .identity
        let ink = CGColor(gray: lightInk ? 1 : 0, alpha: 1)
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        for command in commands {
            switch command {
            case .text(let line, let position):
                context.textPosition = position
                CTLineDraw(line, context)
            case .rule(let start, let end, let weight):
                context.setLineWidth(weight)
                context.move(to: start)
                context.addLine(to: end)
                context.strokePath()
            }
        }
        return context.makeImage()
    }
}
