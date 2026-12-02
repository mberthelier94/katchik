import CoreGraphics
import CoreImage

final class AnnotationRenderer {
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    private let image: CGImage
    private let bounds: CGRect
    private lazy var blurredImage = makeBlurredImage()

    init(_ image: CGImage, size: CGSize? = nil) {
        self.image = image
        bounds = CGRect(origin: .zero, size: size ?? CGSize(width: image.width, height: image.height))
    }

    func draw(_ layers: [Annotation], in context: CGContext) -> Bool {
        let blurRegions = layers.compactMap { layer -> CGRect? in
            guard case let .blur(rect) = layer else { return nil }
            let region = rect.integral.intersection(bounds)
            return region.isEmpty ? nil : region
        }
        let blur = blurRegions.isEmpty ? nil : blurredImage
        context.saveGState()
        for region in blurRegions {
            // Draw the original only outside the blur, including when a PNG has transparency.
            context.beginPath()
            context.addRects([bounds, region])
            context.clip(using: .evenOdd)
        }
        context.draw(image, in: bounds)
        context.restoreGState()

        if !blurRegions.isEmpty {
            context.saveGState()
            context.clip(to: blurRegions)
            if let blur {
                context.draw(blur, in: bounds)
            } else {
                context.setFillColor(CGColor(gray: 0.18, alpha: 1))
                context.fill(bounds)
            }
            context.restoreGState()
        }

        var step = 0
        for layer in layers {
            if layer.tool == .step { step += 1 }
            layer.draw(in: context, stepNumber: step)
        }
        return blurRegions.isEmpty || blur != nil
    }

    private func makeBlurredImage() -> CGImage? {
        // A blur loses fine detail, so one small texture can be reused during drags and export.
        let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
        let width = max(1, (CGFloat(image.width) * scale).rounded())
        let height = max(1, (CGFloat(image.height) * scale).rounded())
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let input = CIImage(cgImage: image).transformed(
            by: CGAffineTransform(scaleX: width / CGFloat(image.width), y: height / CGFloat(image.height)),
            highQualityDownsample: true
        )
        let pixelsPerPoint = min(width / bounds.width, height / bounds.height)
        let radius = min(60, max(8, min(bounds.width, bounds.height) * 0.025))
        let filtered = input.clampedToExtent().applyingGaussianBlur(sigma: max(0.65, radius * pixelsPerPoint))
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        return Self.imageContext.createCGImage(filtered, from: extent, format: .RGBA8, colorSpace: colorSpace)
    }
}
