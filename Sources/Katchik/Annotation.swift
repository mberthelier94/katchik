import AppKit
import CoreText

enum TextWeight: String, CaseIterable, Codable {
    case light, regular, medium, semibold, bold, heavy, black

    var title: String {
        switch self {
        case .light: return "Léger"
        case .regular: return "Normal"
        case .medium: return "Moyen"
        case .semibold: return "Demi-gras"
        case .bold: return "Gras"
        case .heavy: return "Extra-gras"
        case .black: return "Noir"
        }
    }

    var fontWeight: NSFont.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }

    var isBold: Bool { self == .bold || self == .heavy || self == .black }
}

struct TextFormat: Equatable, Codable {
    var size: CGFloat = 24
    var family: String?
    var weight: TextWeight = .regular
    var italic = false
    var underline = false
    var strikethrough = false

    func font(at scale: CGFloat = 1) -> NSFont {
        let points = max(0.1, size * scale)
        var face = NSFont.systemFont(ofSize: points, weight: weight.fontWeight)
        if let family {
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight.fontWeight.rawValue]
            ])
            face = NSFont(descriptor: descriptor, size: points) ?? face
        }
        guard italic else { return face }
        if let italicFace = CTFontCreateCopyWithSymbolicTraits(face, points, nil, .italicTrait, .italicTrait) {
            return italicFace as NSFont
        }
        var shear = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(face, points, &shear, nil) as NSFont
    }
}

private struct TextLine {
    let font: NSFont
    let line: CTLine
    let width: CGFloat
    let baseline: CGPoint

    init(_ value: String, anchor: CGPoint, color: CGColor, format: TextFormat) {
        font = format.font()
        let string = NSAttributedString(string: value, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
        line = CTLineCreateWithAttributedString(string)
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        baseline = CGPoint(x: anchor.x, y: anchor.y - font.ascender)
    }

    var bounds: CGRect {
        let box = CGRect(x: 0, y: font.descender, width: max(1, width), height: font.ascender - font.descender)
        return box.union(CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
            .offsetBy(dx: baseline.x, dy: baseline.y)
    }

    func draw(in ctx: CGContext, color: CGColor, format: TextFormat) {
        ctx.textMatrix = .identity
        ctx.textPosition = baseline
        if format.weight.isBold, !CTFontGetSymbolicTraits(font).contains(.boldTrait) {
            ctx.setTextDrawingMode(.fillStroke)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(format.size * 0.025)
        }
        CTLineDraw(line, ctx)
        let thickness = max(0.5, CTFontGetUnderlineThickness(font))
        ctx.setFillColor(color)
        func rule(at offset: CGFloat) {
            ctx.fill(CGRect(x: baseline.x, y: baseline.y + offset - thickness / 2,
                            width: width, height: thickness))
        }
        if format.underline { rule(at: CTFontGetUnderlinePosition(font)) }
        if format.strikethrough { rule(at: font.xHeight * 0.48) }
    }
}

extension CGRect {
    func constrainedOrigin(in area: CGRect) -> CGRect {
        func shifted(_ origin: CGFloat, remaining: CGFloat, start: CGFloat) -> CGFloat {
            min(max(origin, start + min(0, remaining)), start + max(0, remaining))
        }
        return CGRect(x: shifted(minX, remaining: area.width - width, start: area.minX),
                      y: shifted(minY, remaining: area.height - height, start: area.minY), width: width, height: height)
    }
}

struct ResizeHandle: Equatable {
    let x, y: Int
    static let corners = [Self(x: -1, y: 1), Self(x: 1, y: 1), Self(x: 1, y: -1), Self(x: -1, y: -1)]
    static let horizontal = [Self(x: -1, y: 0), Self(x: 1, y: 0)]
    static let vertical = [Self(x: 0, y: 1), Self(x: 0, y: -1)]
    var opposite: Self { Self(x: -x, y: -y) }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + CGFloat(x) * rect.width / 2, y: rect.midY + CGFloat(y) * rect.height / 2)
    }

    func resizedBox(_ rect: CGRect, dx: CGFloat, dy: CGFloat, in image: CGRect) -> CGRect {
        let moving = point(in: rect)
        let fixed = opposite.point(in: rect)
        let nextX = min(max(image.minX, moving.x + dx), image.maxX)
        let nextY = min(max(image.minY, moving.y + dy), image.maxY)
        let width = x == 0 ? rect.width : max(min(2, rect.width), CGFloat(x) * (nextX - fixed.x))
        let height = y == 0 ? rect.height : max(min(2, rect.height), CGFloat(y) * (nextY - fixed.y))
        return CGRect(x: x < 0 ? fixed.x - width : rect.minX,
                      y: y < 0 ? fixed.y - height : rect.minY, width: width, height: height)
    }

    func uniformScale(for rect: CGRect, dx: CGFloat, dy: CGFloat, in image: CGRect) -> CGFloat {
        let visible = rect.intersection(image)
        let fx = 1 + CGFloat(x) * dx / max(1, visible.width)
        let fy = 1 + CGFloat(y) * dy / max(1, visible.height)
        let factor = abs(fx - 1) > abs(fy - 1) ? fx : fy
        let fixed = opposite.point(in: rect)
        let roomX = x > 0 ? image.maxX - fixed.x : fixed.x - image.minX
        let roomY = y > 0 ? image.maxY - fixed.y : fixed.y - image.minY
        let maximum = max(1, min(roomX / max(1, rect.width), roomY / max(1, rect.height)))
        return min(factor, maximum)
    }
}

private let arrowHeadLengthLimit: CGFloat = 0.48
private let arrowWingRatio: CGFloat = 0.55

private func arrowPath(from tail: CGPoint, to tip: CGPoint, width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let length = hypot(tip.x - tail.x, tip.y - tail.y)
    guard length > 0, width > 0 else { return path }
    let dx = (tip.x - tail.x) / length, dy = (tip.y - tail.y) / length
    let head = min(4.5 * width, length * arrowHeadLengthLimit)
    let wing = head * arrowWingRatio
    let shaft = min(width / 2, wing / 2)
    let neck = CGPoint(x: tip.x - head * dx, y: tip.y - head * dy)
    func side(_ point: CGPoint, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: point.x - dy * distance, y: point.y + dx * distance)
    }
    path.addLines(between: [side(tail, shaft), side(neck, shaft), side(neck, wing),
                            tip, side(neck, -wing), side(neck, -shaft), side(tail, -shaft)])
    path.closeSubpath()
    return path
}

private func markerPath(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return path
}

func automaticStepInk(on color: CGColor) -> CGColor {
    let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) ?? .black
    let brightness = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    return CGColor(gray: brightness > 0.58 ? 0.09 : 1, alpha: 1)
}

private func drawStep(_ number: Int, in circle: CGRect, color: CGColor, numberColor: CGColor?, context: CGContext) {
    guard circle.width > 0, number > 0 else { return }
    context.setFillColor(color.copy(alpha: 1) ?? color)
    context.fillEllipse(in: circle)
    let ring = circle.width * 0.045
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.86))
    context.setLineWidth(ring)
    context.strokeEllipse(in: circle.insetBy(dx: ring / 2, dy: ring / 2))
    let value = String(number)
    let ink = numberColor ?? automaticStepInk(on: color)
    let size = circle.width * min(0.52, 1.12 / CGFloat(value.count))
    let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
        .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink
    ]))
    let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: circle.midX - glyphs.midX, y: circle.midY - glyphs.midY)
    CTLineDraw(line, context)
}

enum Annotation: Equatable {
    case outline(DrawingTool, CGRect, CGColor, CGFloat)
    case text(String, CGPoint, CGColor, TextFormat)
    case arrow(CGPoint, CGPoint, CGColor, CGFloat)
    case blur(CGRect, radius: CGFloat? = nil)
    case highlighter([CGPoint], CGColor, CGFloat, opacity: CGFloat = defaultHighlightOpacity)
    case step(CGPoint, CGColor, CGFloat, numberColor: CGColor? = nil)

    static let defaultHighlightOpacity: CGFloat = 0.36

    static func defaultBlurRadius(for size: CGSize) -> CGFloat {
        min(60, max(8, min(size.width, size.height) * 0.025))
    }

    var maximumStrokeWidth: CGFloat? {
        switch self {
        case let .outline(_, rect, _, _): return min(rect.width, rect.height) / 3
        case let .arrow(tail, tip, _, _): return hypot(tip.x - tail.x, tip.y - tail.y) * arrowHeadLengthLimit * arrowWingRatio
        default: return nil
        }
    }

    // Screenshots saved with Déclic 0.2 use the semibold system font.
    static func text(_ value: String, _ origin: CGPoint, _ color: CGColor, _ size: CGFloat) -> Self {
        .text(value, origin, color, TextFormat(size: size, weight: .semibold))
    }

    var bounds: CGRect {
        switch self {
        case let .outline(_, rect, _, _), let .blur(rect, _): return rect
        case let .text(value, anchor, color, format): return TextLine(value, anchor: anchor, color: color, format: format).bounds
        case let .arrow(tail, tip, _, width): return arrowPath(from: tail, to: tip, width: width).boundingBoxOfPath
        case let .highlighter(points, _, width, _): return markerPath(points).boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2)
        case let .step(center, _, diameter, _):
            return CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        }
    }

    var tool: DrawingTool {
        switch self {
        case let .outline(tool, _, _, _): return tool
        case .text: return .text
        case .arrow: return .arrow
        case .blur: return .blur
        case .highlighter: return .highlighter
        case .step: return .step
        }
    }

    var textFormat: TextFormat? {
        if case let .text(_, _, _, format) = self { return format }
        return nil
    }

    var color: CGColor? {
        switch self {
        case let .outline(_, _, color, _), let .text(_, _, color, _), let .arrow(_, _, color, _),
             let .highlighter(_, color, _, _), let .step(_, color, _, _): return color
        case .blur: return nil
        }
    }

    func colored(_ color: CGColor) -> Self {
        switch self {
        case let .outline(tool, rect, _, stroke): return .outline(tool, rect, color, stroke)
        case let .text(value, point, _, format): return .text(value, point, color, format)
        case let .arrow(tail, tip, _, width): return .arrow(tail, tip, color, width)
        case let .highlighter(points, _, width, opacity): return .highlighter(points, color, width, opacity: opacity)
        case let .step(center, _, diameter, ink): return .step(center, color, diameter, numberColor: ink)
        case .blur: return self
        }
    }

    func draw(in context: CGContext, stepNumber: Int) {
        context.saveGState()
        defer { context.restoreGState() }
        switch self {
        case let .outline(tool, rect, color, width):
            let stroke = min(width, min(rect.width, rect.height) / 3)
            guard stroke > 0 else { return }
            context.setStrokeColor(color)
            context.setLineWidth(stroke)
            context.setLineJoin(.round)
            let pathRect = rect.insetBy(dx: stroke / 2, dy: stroke / 2)
            if tool == .oval { context.strokeEllipse(in: pathRect) } else { context.stroke(pathRect) }
        case let .text(value, origin, color, format):
            TextLine(value, anchor: origin, color: color, format: format).draw(in: context, color: color, format: format)
        case let .arrow(tail, tip, color, width):
            context.setFillColor(color)
            context.addPath(arrowPath(from: tail, to: tip, width: width))
            context.fillPath()
        case let .highlighter(points, color, width, opacity):
            context.setAlpha(opacity)
            context.setStrokeColor(color)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(width)
            context.addPath(markerPath(points))
            context.strokePath()
        case let .step(_, color, _, ink):
            drawStep(stepNumber, in: bounds, color: color, numberColor: ink, context: context)
        case .blur: break // Applied to the image before drawing the annotations.
        }
    }

    func hit(_ point: CGPoint, tolerance: CGFloat, outlineOnly: Bool) -> Bool {
        switch self {
        case let .arrow(tail, tip, _, width):
            let path = arrowPath(from: tail, to: tip, width: width)
            return path.contains(point) || path.copy(strokingWithWidth: tolerance * 2, lineCap: .round,
                                                     lineJoin: .round, miterLimit: 1).contains(point)
        case let .highlighter(points, _, width, _):
            return markerPath(points).copy(strokingWithWidth: width + tolerance * 2, lineCap: .round,
                                           lineJoin: .round, miterLimit: 1).contains(point)
        case let .step(center, _, diameter, _):
            return hypot(point.x - center.x, point.y - center.y) <= diameter / 2 + tolerance
        case let .outline(tool, rect, _, stroke):
            func contains(in box: CGRect) -> Bool {
                guard box.width > 0, box.height > 0 else { return false }
                if tool == .rectangle { return box.contains(point) }
                let dx = (point.x - box.midX) / (box.width / 2)
                let dy = (point.y - box.midY) / (box.height / 2)
                return dx * dx + dy * dy <= 1
            }
            guard contains(in: rect.insetBy(dx: -tolerance, dy: -tolerance)) else { return false }
            let inset = stroke + tolerance
            return !outlineOnly || min(rect.width, rect.height) <= inset * 2 || !contains(in: rect.insetBy(dx: inset, dy: inset))
        case .blur, .text:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    func offset(dx: CGFloat, dy: CGFloat) -> Self {
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + dx, y: point.y + dy) }
        switch self {
        case let .outline(tool, rect, color, stroke): return .outline(tool, rect.offsetBy(dx: dx, dy: dy), color, stroke)
        case let .text(value, point, color, format): return .text(value, moved(point), color, format)
        case let .arrow(tail, tip, color, width): return .arrow(moved(tail), moved(tip), color, width)
        case let .blur(rect, radius): return .blur(rect.offsetBy(dx: dx, dy: dy), radius: radius)
        case let .highlighter(points, color, width, opacity): return .highlighter(points.map(moved), color, width, opacity: opacity)
        case let .step(center, color, diameter, ink): return .step(moved(center), color, diameter, numberColor: ink)
        }
    }

    func keptInside(_ image: CGRect) -> Self {
        let rect = bounds
        let fitted = rect.constrainedOrigin(in: image)
        return offset(dx: fitted.minX - rect.minX, dy: fitted.minY - rect.minY)
    }

    func resized(_ handle: ResizeHandle, dx: CGFloat, dy: CGFloat, in image: CGRect) -> Self {
        let rect = bounds
        let fixed = handle.opposite.point(in: rect)
        switch self {
        case let .outline(tool, _, color, stroke):
            return .outline(tool, handle.resizedBox(rect, dx: dx, dy: dy, in: image), color, stroke)
        case let .blur(_, radius):
            return .blur(handle.resizedBox(rect, dx: dx, dy: dy, in: image), radius: radius)
        case let .arrow(tail, tip, color, width):
            let moving = handle.x < 0 ? tail : tip
            let anchor = handle.x < 0 ? tip : tail
            let point = CGPoint(x: min(max(image.minX, moving.x + dx), image.maxX),
                                y: min(max(image.minY, moving.y + dy), image.maxY))
            guard hypot(point.x - anchor.x, point.y - anchor.y) >= 1 else { return self }
            return handle.x < 0 ? .arrow(point, tip, color, width) : .arrow(tail, point, color, width)
        case let .highlighter(points, color, width, opacity):
            let factor = max(1 / max(1, width), handle.uniformScale(for: rect, dx: dx, dy: dy, in: image))
            let scaled = points.map { CGPoint(x: fixed.x + ($0.x - fixed.x) * factor,
                                               y: fixed.y + ($0.y - fixed.y) * factor) }
            return Self.highlighter(scaled, color, width * factor, opacity: opacity).keptInside(image)
        case let .step(_, color, diameter, ink):
            let factor = handle.uniformScale(for: rect, dx: dx, dy: dy, in: image)
            let size = max(min(8, diameter), diameter * factor)
            let center = CGPoint(x: fixed.x + CGFloat(handle.x) * size / 2,
                                 y: fixed.y + CGFloat(handle.y) * size / 2)
            return Self.step(center, color, size, numberColor: ink).keptInside(image)
        case let .text(value, anchor, color, current):
            var format = current
            format.size = max(1, current.size * handle.uniformScale(for: rect, dx: dx, dy: dy, in: image))
            let item = Self.text(value, anchor, color, format)
            let opposite = handle.opposite.point(in: item.bounds)
            return item.offset(dx: fixed.x - opposite.x, dy: fixed.y - opposite.y).keptInside(image)
        }
    }
}
