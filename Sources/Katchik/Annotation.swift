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

struct ResizeHandle: Equatable {
    let x, y: Int
    static let corners = [Self(x: -1, y: 1), Self(x: 1, y: 1), Self(x: 1, y: -1), Self(x: -1, y: -1)]
    static let horizontal = [Self(x: -1, y: 0), Self(x: 1, y: 0)]
    static let vertical = [Self(x: 0, y: 1), Self(x: 0, y: -1)]
    var opposite: Self { Self(x: -x, y: -y) }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + CGFloat(x) * rect.width / 2, y: rect.midY + CGFloat(y) * rect.height / 2)
    }
}

enum Annotation: Equatable {
    case outline(DrawingTool, CGRect, CGColor, CGFloat)
    case text(String, CGPoint, CGColor, TextFormat)

    // Screenshots saved with Déclic 0.2 use the semibold system font.
    static func text(_ value: String, _ origin: CGPoint, _ color: CGColor, _ size: CGFloat) -> Self {
        .text(value, origin, color, TextFormat(size: size, weight: .semibold))
    }

    var bounds: CGRect {
        switch self {
        case let .outline(_, rect, _, _): return rect
        case let .text(value, anchor, color, format): return TextLine(value, anchor: anchor, color: color, format: format).bounds
        }
    }

    var textFormat: TextFormat? {
        if case let .text(_, _, _, format) = self { return format }
        return nil
    }

    var color: CGColor {
        switch self {
        case let .outline(_, _, color, _), let .text(_, _, color, _): return color
        }
    }

    func colored(_ color: CGColor) -> Self {
        switch self {
        case let .outline(tool, rect, _, stroke): return .outline(tool, rect, color, stroke)
        case let .text(value, point, _, format): return .text(value, point, color, format)
        }
    }

    func draw(in context: CGContext) {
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
        }
    }

    func hit(_ point: CGPoint, tolerance: CGFloat, outlineOnly: Bool) -> Bool {
        guard case let .outline(tool, rect, _, stroke) = self else {
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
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
    }

    func offset(dx: CGFloat, dy: CGFloat) -> Self {
        switch self {
        case let .outline(tool, rect, color, stroke): return .outline(tool, rect.offsetBy(dx: dx, dy: dy), color, stroke)
        case let .text(value, point, color, format): return .text(value, CGPoint(x: point.x + dx, y: point.y + dy), color, format)
        }
    }

    func keptInside(_ image: CGRect) -> Self {
        let rect = bounds
        func shift(_ start: CGFloat, length: CGFloat, limit: CGFloat) -> CGFloat {
            let available = limit - length
            return min(max(start, min(0, available)), max(0, available)) - start
        }
        return offset(dx: shift(rect.minX, length: rect.width, limit: image.width),
                      dy: shift(rect.minY, length: rect.height, limit: image.height))
    }

    func resized(_ handle: ResizeHandle, dx: CGFloat, dy: CGFloat, in image: CGRect) -> Self {
        let rect = bounds
        let moving = handle.point(in: rect)
        let fixed = handle.opposite.point(in: rect)
        let x = min(max(image.minX, moving.x + dx), image.maxX)
        let y = min(max(image.minY, moving.y + dy), image.maxY)
        switch self {
        case let .outline(tool, _, color, stroke):
            let w = handle.x == 0 ? rect.width : max(min(2, rect.width), CGFloat(handle.x) * (x - fixed.x))
            let h = handle.y == 0 ? rect.height : max(min(2, rect.height), CGFloat(handle.y) * (y - fixed.y))
            return .outline(tool, CGRect(x: handle.x < 0 ? fixed.x - w : rect.minX,
                                         y: handle.y < 0 ? fixed.y - h : rect.minY, width: w, height: h), color, stroke)
        case let .text(value, anchor, color, current):
            let visible = rect.intersection(image)
            let fx = 1 + CGFloat(handle.x) * dx / max(1, visible.width)
            let fy = 1 + CGFloat(handle.y) * dy / max(1, visible.height)
            let factor = abs(fx - 1) > abs(fy - 1) ? fx : fy
            let roomX = handle.x > 0 ? image.maxX - fixed.x : fixed.x - image.minX
            let roomY = handle.y > 0 ? image.maxY - fixed.y : fixed.y - image.minY
            let maximum = max(1, min(roomX / max(1, rect.width), roomY / max(1, rect.height)))
            var format = current
            format.size = max(1, current.size * min(factor, maximum))
            let item = Self.text(value, anchor, color, format)
            let opposite = handle.opposite.point(in: item.bounds)
            return item.offset(dx: fixed.x - opposite.x, dy: fixed.y - opposite.y).keptInside(image)
        }
    }
}
