import AppKit

enum AnnotationAdjustment {
    case strokeWidth, blurRadius, highlightOpacity, stepDiameter

    init?(tool: DrawingTool) {
        switch tool {
        case .arrow, .rectangle, .oval: self = .strokeWidth
        case .blur: self = .blurRadius
        case .highlighter: self = .highlightOpacity
        case .step: self = .stepDiameter
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .strokeWidth: return "Épaisseur du trait"
        case .blurRadius: return "Rayon du flou"
        case .highlightOpacity: return "Opacité"
        case .stepDiameter: return "Diamètre du cercle"
        }
    }

    var unit: String { self == .highlightOpacity ? "%" : "px" }

    func range(in image: CGRect, including current: CGFloat, strokeLimit: CGFloat?) -> ClosedRange<CGFloat> {
        let usual: ClosedRange<CGFloat>
        switch self {
        case .strokeWidth:
            let limit = min(64, strokeLimit ?? 64)
            usual = min(1, limit)...limit
        case .blurRadius: usual = 1...96
        case .highlightOpacity: usual = 0...100
        case .stepDiameter:
            let limit = min(200, image.width, image.height)
            usual = min(8, limit)...limit
        }
        // A resized annotation or a very large capture can already exceed a slider’s usual range.
        return min(current, usual.lowerBound)...max(current, usual.upperBound)
    }
}

extension Annotation {
    func adjustmentValue(in image: CGRect) -> CGFloat? {
        switch self {
        case let .outline(_, _, _, width), let .arrow(_, _, _, width): return min(width, maximumStrokeWidth ?? width)
        case let .blur(_, radius): return radius ?? Self.defaultBlurRadius(for: image.size)
        case let .highlighter(_, _, _, opacity): return opacity * 100
        case let .step(_, _, diameter, _): return diameter
        case .text: return nil
        }
    }

    func adjusted(to value: CGFloat, in image: CGRect) -> Self {
        switch self {
        case let .outline(tool, rect, color, _): return .outline(tool, rect, color, value)
        case let .arrow(tail, tip, color, _): return .arrow(tail, tip, color, value)
        case let .blur(rect, _): return .blur(rect, radius: value)
        case let .highlighter(points, color, width, _): return .highlighter(points, color, width, opacity: value / 100)
        case let .step(center, color, diameter, ink):
            guard diameter != value else { return self }
            return Self.step(center, color, min(value, image.width, image.height), numberColor: ink).keptInside(image)
        case .text: return self
        }
    }
}
