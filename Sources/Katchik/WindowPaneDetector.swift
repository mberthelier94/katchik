import CoreGraphics
import ScreenCaptureKit
import Vision

/// Separators of major panes run most of the way across their parent. Text strokes and repeated table rows
/// should leave the whole window selectable. Coordinates returned here are normalized to the window.
enum WindowPaneDetector {
    static func capture(_ window: SCWindow, size: CGSize) async throws -> [CGRect] {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = min(1, 768 / max(size.width, size.height))
        config.width = max(2, Int((size.width * scale).rounded()))
        config.height = max(2, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.scalesToFit = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        return regions(in: image, windowSize: size)
    }

    static func regions(in image: CGImage, windowSize: CGSize) -> [CGRect] {
        let width = image.width, height = image.height
        guard width >= 32, height >= 32, windowSize.width > 0, windowSize.height > 0 else { return [] }
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [] }
        let minX = max(8, Int(72 * CGFloat(width) / windowSize.width))
        let minY = max(6, Int(32 * CGFloat(height) / windowSize.height))

        struct Cut {
            let at: Int
            let score: Int
        }
        func strongestCut(across: Range<Int>, along: Range<Int>, vertical: Bool) -> Cut? {
            let margin = vertical ? minX : minY
            guard across.count >= margin * 2 + 1, along.count >= 12 else { return nil }
            let first = along.lowerBound + 3, last = along.upperBound - 3
            let strideSize = max(1, (last - first) / 80)
            let samples = (last - first + strideSize - 1) / strideSize
            let delta = vertical ? 1 : width
            var lines: [Cut] = []
            var prior = -10
            for pos in (across.lowerBound + margin)..<(across.upperBound - margin) {
                var hits = 0, strength = 0
                for cross in stride(from: first, to: last, by: strideSize) {
                    let i = vertical ? cross * width + pos : pos * width + cross
                    let a = Int(gray[i - delta]), b = Int(gray[i]), c = Int(gray[i + delta])
                    let contrast = max(a, b, c) - min(a, b, c)
                    if contrast >= 9 { hits += 1; strength += min(contrast, 48) }
                }
                guard hits * 100 >= samples * 73 else { continue }
                let cut = Cut(at: pos, score: (hits * 100 + strength / 6) / samples)
                if pos - prior > 3 { lines.append(cut) }
                else if let last = lines.last, cut.score > last.score { lines[lines.count - 1] = cut }
                prior = pos
            }
            guard lines.count <= 5 else { return nil }
            return lines.max { $0.score < $1.score }
        }

        var leaves: [CGRect] = []
        func partition(x: Range<Int>, y: Range<Int>, depth: Int) {
            if depth < 3 {
                let v = strongestCut(across: x, along: y, vertical: true)
                let h = strongestCut(across: y, along: x, vertical: false)
                if let v, v.score >= (h?.score ?? 0) {
                    partition(x: x.lowerBound..<v.at, y: y, depth: depth + 1)
                    partition(x: v.at..<x.upperBound, y: y, depth: depth + 1)
                    return
                }
                if let h {
                    partition(x: x, y: y.lowerBound..<h.at, depth: depth + 1)
                    partition(x: x, y: h.at..<y.upperBound, depth: depth + 1)
                    return
                }
            }
            leaves.append(CGRect(x: CGFloat(x.lowerBound) / CGFloat(width), y: CGFloat(y.lowerBound) / CGFloat(height),
                                 width: CGFloat(x.count) / CGFloat(width), height: CGFloat(y.count) / CGFloat(height)))
        }
        partition(x: 0..<width, y: 0..<height, depth: 0)
        let splitPanes = leaves.count > 1 ? leaves.filter { $0.width * windowSize.width >= 72 && $0.height * windowSize.height >= 56 } : []
        let frames = outlinedRegions(in: image, windowSize: windowSize)
        return (splitPanes + frames).sorted { $0.width * $0.height < $1.width * $1.height }
    }

    private static func outlinedRegions(in image: CGImage, windowSize: CGSize) -> [CGRect] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 12
        request.minimumSize = 0.13
        request.minimumAspectRatio = 0.14
        request.minimumConfidence = 0.75
        request.quadratureTolerance = 6
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { box in
            let rect = box.boundingBox
            // Only upright, interior frames. Window edges, table rows and small controls are poor targets.
            guard rect.minX > 0.006, rect.maxX < 0.994, rect.minY > 0.006, rect.maxY < 0.994,
                  (0.04...0.85).contains(rect.width * rect.height),
                  rect.width * windowSize.width >= 88, rect.height * windowSize.height >= 56,
                  abs(box.topLeft.y - box.topRight.y) * CGFloat(image.height) <= 3,
                  abs(box.bottomLeft.y - box.bottomRight.y) * CGFloat(image.height) <= 3,
                  abs(box.topLeft.x - box.bottomLeft.x) * CGFloat(image.width) <= 3,
                  abs(box.topRight.x - box.bottomRight.x) * CGFloat(image.width) <= 3 else { return nil }
            return CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
        }
    }
}
