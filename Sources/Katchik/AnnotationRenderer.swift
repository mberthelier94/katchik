import CoreGraphics
import CoreImage

final class AnnotationRenderer {
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    private let image: CGImage
    private let bounds: CGRect
    private let blurCache = NSCache<NSNumber, CGImage>()

    init(_ image: CGImage, size: CGSize? = nil) {
        self.image = image
        bounds = CGRect(origin: .zero, size: size ?? CGSize(width: image.width, height: image.height))
        blurCache.countLimit = 6
        blurCache.totalCostLimit = 16 * 1024 * 1024
    }

    func draw(_ layers: [Annotation], in context: CGContext) -> Bool {
        var regionsByRadius: [CGFloat: [CGRect]] = [:]
        for layer in layers {
            guard case let .blur(rect, radius) = layer else { continue }
            let region = rect.integral.intersection(bounds)
            if !region.isEmpty {
                regionsByRadius[radius ?? Annotation.defaultBlurRadius(for: bounds.size), default: []].append(region)
            }
        }
        var complete = true
        context.saveGState()
        // Paint each pixel once, even in a transparent PNG. The stronger blur wins at overlaps.
        for (radius, regions) in regionsByRadius.sorted(by: { $0.key > $1.key }) {
            context.saveGState()
            context.clip(to: regions)
            if let blur = blurredImage(radius: radius) {
                context.draw(blur, in: bounds)
            } else {
                complete = false
                context.setFillColor(CGColor(gray: 0.18, alpha: 1))
                context.fill(bounds)
            }
            context.restoreGState()
            for region in regions {
                context.beginPath()
                context.addRects([bounds, region])
                context.clip(using: .evenOdd)
            }
        }
        context.draw(image, in: bounds)
        context.restoreGState()

        var step = 0
        for layer in layers {
            if layer.tool == .step { step += 1 }
            layer.draw(in: context, stepNumber: step)
        }
        return complete
    }

    private func blurredImage(radius: CGFloat) -> CGImage? {
        let key = NSNumber(value: Double(radius))
        if let cached = blurCache.object(forKey: key) { return cached }
        let sourceScale = min(CGFloat(image.width) / bounds.width, CGFloat(image.height) / bounds.height)
        let overviewScale = 960 / CGFloat(max(image.width, image.height))
        // Mild blurs need more source detail than a strongly blurred overview.
        let scale = min(1, max(overviewScale, 0.65 / (radius * sourceScale)))
        let width = max(1, (CGFloat(image.width) * scale).rounded())
        let height = max(1, (CGFloat(image.height) * scale).rounded())
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let input = CIImage(cgImage: image).transformed(
            by: CGAffineTransform(scaleX: width / CGFloat(image.width), y: height / CGFloat(image.height)),
            highQualityDownsample: true
        )
        let pixelsPerPoint = min(width / bounds.width, height / bounds.height)
        let filtered = input.clampedToExtent().applyingGaussianBlur(sigma: max(0.65, radius * pixelsPerPoint))
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let output = Self.imageContext.createCGImage(filtered, from: extent, format: .RGBA8, colorSpace: colorSpace) else { return nil }
        blurCache.setObject(output, forKey: key, cost: output.bytesPerRow * output.height)
        return output
    }
}
