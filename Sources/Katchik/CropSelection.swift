import AppKit

struct CropSelection {
    static let handles = ResizeHandle.corners + ResizeHandle.horizontal + ResizeHandle.vertical
    var rect: CGRect
    private enum Gesture { case draw, move, resize(ResizeHandle) }
    private var gesture: Gesture?
    private var initial = CGRect.zero
    private var start = CGPoint.zero

    init(rect: CGRect) { self.rect = rect }

    mutating func begin(at point: CGPoint, radius: CGFloat, in bounds: CGRect) {
        start = point
        initial = rect
        let hit = Self.handles.map { ($0, $0.point(in: rect)) }
            .map { ($0.0, hypot(point.x - $0.1.x, point.y - $0.1.y)) }
            .min { $0.1 < $1.1 }
        if let hit, hit.1 <= radius { gesture = .resize(hit.0) }
        else { gesture = rect != bounds && rect.contains(point) ? .move : .draw }
    }

    mutating func update(to point: CGPoint, in bounds: CGRect) {
        guard let gesture else { return }
        let dx = point.x - start.x, dy = point.y - start.y
        switch gesture {
        case .draw:
            let next = CGRect(between: start, and: point).integral.intersection(bounds)
            if !next.isEmpty { rect = next }
        case .move:
            rect = initial.offsetBy(dx: dx.rounded(), dy: dy.rounded()).constrainedOrigin(in: bounds)
        case .resize(let handle):
            rect = handle.resizedBox(initial, dx: dx.rounded(), dy: dy.rounded(), in: bounds).intersection(bounds)
        }
    }

    mutating func end() { gesture = nil }

    func draw(in context: CGContext, image: CGRect, frame: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addRects([image, frame])
        context.setFillColor(NSColor.black.withAlphaComponent(0.52).cgColor)
        context.fillPath(using: .evenOdd)
        context.setLineWidth(2)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(frame)
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        context.stroke(frame.insetBy(dx: -1, dy: -1))
        context.setFillColor(NSColor.white.cgColor)
        for handle in Self.handles {
            let p = handle.point(in: frame)
            let grip = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            context.fill(grip)
            context.stroke(grip)
        }
    }
}
