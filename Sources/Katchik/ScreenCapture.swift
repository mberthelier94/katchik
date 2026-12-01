import AppKit
import ScreenCaptureKit

struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    @MainActor static var current: [Self] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return Self(id: id.uint32Value, frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }

    static func outputSize(for selection: CGRect, on displays: [CaptureDisplay]) -> CGSize? {
        guard !selection.isEmpty else { return nil }
        // A mirrored pair can cover the same region. ScreenGrab returns the first full image.
        let single = displays.first { selection.intersection($0.frame) == selection }
        let scale = single?.scale ?? displays.filter { !selection.intersection($0.frame).isEmpty }.map(\.scale).max()
        guard let scale else { return nil }
        return CGSize(width: (selection.width * scale).rounded(), height: (selection.height * scale).rounded())
    }

    func sourceRect(for intersection: CGRect) -> CGRect {
        // ScreenCaptureKit uses the display's top-left. AppKit uses a global bottom-left origin.
        CGRect(x: intersection.minX - frame.minX, y: frame.maxY - intersection.maxY,
               width: intersection.width, height: intersection.height)
    }
}

enum ScreenGrab {
    static func image(in selection: CGRect, displays: [CaptureDisplay]) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        var pieces: [(rect: CGRect, image: CGImage)] = []
        guard let output = CaptureDisplay.outputSize(for: selection, on: displays) else { throw KatchikError.display }
        for screen in displays {
            let rect = selection.intersection(screen.frame)
            guard !rect.isNull, !rect.isEmpty else { continue }
            guard let display = content.displays.first(where: { $0.displayID == screen.id })
            else { throw KatchikError.display }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = screen.sourceRect(for: rect)
            config.width = Int((rect.width * screen.scale).rounded())
            config.height = Int((rect.height * screen.scale).rounded())
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            if rect == selection { return image }
            pieces.append((rect, image))
        }
        guard let first = pieces.first else { throw KatchikError.display }
        let context = try imageContext(width: Int(output.width), height: Int(output.height), colorSpace: first.image.colorSpace)
        context.scaleBy(x: output.width / selection.width, y: output.height / selection.height)
        for piece in pieces {
            context.draw(piece.image, in: piece.rect.offsetBy(dx: -selection.minX, dy: -selection.minY))
        }
        guard let result = context.makeImage() else { throw KatchikError.image }
        return result
    }
}

extension CGRect {
    init(between start: CGPoint, and end: CGPoint) {
        self.init(x: min(start.x, end.x), y: min(start.y, end.y),
                  width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
}

struct RegionGesture {
    static let holdDuration: TimeInterval = 0.45
    private static let dragDistance: CGFloat = 5
    private var start: CGPoint?
    private var downTime: TimeInterval = 0
    private var limit: CGRect?
    private(set) var current: CGPoint?
    private(set) var target: CaptureTarget?
    private(set) var drawing = false
    var pressed: Bool { start != nil }

    var region: CGRect? {
        guard drawing, let start, let current else { return target?.rect }
        return CGRect(between: start, and: current).integral
    }

    mutating func hover(at point: CGPoint, target: CaptureTarget?) {
        guard !pressed else { return }
        current = point
        self.target = target
    }

    mutating func press(at point: CGPoint, time: TimeInterval, limit: CGRect?) {
        start = point
        current = point
        downTime = time
        self.limit = limit
    }

    mutating func hold() {
        if pressed { drawing = true }
    }

    mutating func drag(to point: CGPoint, time: TimeInterval) {
        guard let start else { return }
        if time - downTime >= Self.holdDuration || hypot(point.x - start.x, point.y - start.y) >= Self.dragDistance {
            drawing = true
        }
        if let limit {
            current = CGPoint(x: min(max(point.x, limit.minX), limit.maxX), y: min(max(point.y, limit.minY), limit.maxY))
        } else {
            current = point
        }
    }

    mutating func release(at point: CGPoint, time: TimeInterval) -> CGRect? {
        guard pressed else { return nil }
        drag(to: point, time: time)
        let drewRegion = drawing
        let selected = region
        let fallback = target?.rect
        start = nil
        limit = nil
        drawing = false
        if let selected, selected.width >= 2, selected.height >= 2 { return selected }
        return drewRegion ? fallback : selected
    }
}

@MainActor final class RegionSelector {
    private var panels: [SelectionPanel] = []
    private var completion: ((CGRect?) -> Void)?
    private var selectionScreens: [CGRect] = []
    private var suggestions: WindowSuggestions?
    private var holdTask: Task<Void, Never>?
    private var inputMonitor: Any?
    private(set) var gesture = RegionGesture()
    private(set) var videoResolution: MovieResolution?
    var isSelecting: Bool { completion != nil }

    func begin(on displays: [CaptureDisplay], videoResolution: MovieResolution? = nil, _ completion: @escaping (CGRect?) -> Void) {
        guard !isSelecting else { return }
        self.completion = completion
        self.videoResolution = videoResolution
        selectionScreens = displays.map(\.frame)
        let pointer = NSEvent.mouseLocation
        suggestions = WindowSuggestions(displays: displays, singleDisplay: videoResolution != nil) { [weak self] in
            guard let self, let point = self.gesture.current else { return }
            self.mouseMoved(to: point)
        }
        mouseMoved(to: pointer)
        var focused: SelectionPanel?
        for screen in displays {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.animationBehavior = .none
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovable = false
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.selector = self
            view.displays = displays
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panel.makeFirstResponder(view)
            panels.append(panel)
            if screen.frame.contains(pointer) { focused = panel }
        }
        guard let keyPanel = focused ?? panels.first else { cancel(); return }
        NSApp.activate(ignoringOtherApps: true)
        keyPanel.makeKey()
        if let content = keyPanel.contentView { keyPanel.makeFirstResponder(content) }
        installInputMonitor()
        NSCursor.crosshair.set()
    }

    private func installInputMonitor() {
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown]) {
            [weak self] event in
            guard let self, self.isSelecting, let panel = event.window as? SelectionPanel,
                  self.panels.contains(where: { $0 === panel }) else { return event }
            let point = panel.convertPoint(toScreen: event.locationInWindow)
            switch event.type {
            case .leftMouseDown:
                self.mouseDown(at: point, time: event.timestamp)
            case .leftMouseDragged:
                self.mouseDragged(to: point, time: event.timestamp)
            case .leftMouseUp:
                self.mouseUp(at: point, time: event.timestamp)
            case .rightMouseDown:
                self.cancel()
                return nil
            case .keyDown where event.keyCode == 53:
                self.cancel()
                return nil
            default:
                return event
            }
            return nil
        }
    }

    func mouseMoved(to point: CGPoint) {
        guard isSelecting, !gesture.pressed else { return }
        gesture.hover(at: point, target: suggestions?.target(at: point))
        redraw()
    }

    func mouseDown(at point: CGPoint, time: TimeInterval) {
        guard isSelecting, !gesture.pressed else { return }
        if gesture.current != point { mouseMoved(to: point) }
        let limit = videoResolution == nil ? nil : selectionScreens.first { $0.contains(point) }
        gesture.press(at: point, time: time, limit: limit)
        suggestions?.cancel()
        for panel in panels { panel.displayIfNeeded() }
        holdTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(RegionGesture.holdDuration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.gesture.hold()
            self.redraw()
        }
    }

    func mouseDragged(to point: CGPoint, time: TimeInterval) {
        guard gesture.pressed else { return }
        gesture.drag(to: point, time: time)
        redraw()
    }

    private func redraw() {
        for panel in panels { panel.contentView?.needsDisplay = true }
    }

    func mouseUp(at point: CGPoint, time: TimeInterval) {
        guard gesture.pressed else { return }
        holdTask?.cancel()
        holdTask = nil
        if let rect = gesture.release(at: point, time: time) { finish(rect) }
        else { mouseMoved(to: point) }
    }

    func cancel() { finish(nil) }

    private func finish(_ result: CGRect?) {
        let callback = completion
        completion = nil
        holdTask?.cancel()
        holdTask = nil
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
        suggestions?.cancel()
        suggestions = nil
        gesture = RegionGesture()
        selectionScreens = []
        videoResolution = nil
        for panel in panels { panel.orderOut(nil); panel.close() }
        panels.removeAll()
        NSCursor.arrow.set()
        callback?(result)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class SelectionView: NSView {
    weak var selector: RegionSelector?
    var displays: [CaptureDisplay] = []
    private var hoverTracking: NSTrackingArea?
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let window, let selector else { return }
        let gesture = selector.gesture
        context.clear(bounds)
        context.addRect(bounds)
        let rect = gesture.region.map { window.convertFromScreen($0) }
        if let rect { context.addRect(rect) }
        context.setFillColor(NSColor.black.withAlphaComponent(0.23).cgColor)
        context.fillPath(using: .evenOdd)
        if let rect, rect.intersects(bounds), rect.width >= 2, rect.height >= 2 {
            let outline = rect.insetBy(dx: 1, dy: 1)
            let tint = gesture.drawing ? NSColor.white : NSColor(srgbRed: 1, green: 0.65, blue: 0.50, alpha: 1)
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.85).cgColor)
            context.setLineWidth(3)
            context.stroke(outline)
            context.setStrokeColor(tint.cgColor)
            context.setLineWidth(1.5)
            context.stroke(outline)
        }
        guard let pointer = gesture.current else { return }
        let local = window.convertPoint(fromScreen: pointer)
        guard bounds.contains(local) else { return }
        if let region = gesture.region, let pixels = CaptureDisplay.outputSize(for: region, on: displays) {
            let size = selector.videoResolution?.fit(pixels) ?? pixels
            let dimensions = "\(Int(size.width)) × \(Int(size.height)) px"
            let label = gesture.drawing ? dimensions : "\(gesture.target?.kind.rawValue ?? "Zone") · \(dimensions)"
            let hint = gesture.drawing ? "Relâchez pour valider · Échap pour annuler" :
                "Clic pour choisir · Maintenir et glisser · Échap pour annuler"
            drawHint(label, instruction: hint, near: local)
        } else {
            drawHint("Zone libre", instruction: "Glissez pour tracer · Échap pour annuler", near: local)
        }
    }

    private func drawHint(_ text: String, instruction: String, near pointer: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white
        ]
        let detail: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white.withAlphaComponent(0.86)
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let width = ceil(max(size.width, (instruction as NSString).size(withAttributes: detail).width)) + 22
        let height: CGFloat = 45
        let x = min(max(bounds.minX + 6, pointer.x + 14), bounds.maxX - width - 6)
        let below = pointer.y - height - 14
        let y = below >= bounds.minY + 6 ? below : min(pointer.y + 14, bounds.maxY - height - 6)
        let box = CGRect(x: x, y: y, width: width, height: height)
        AppPalette.ink.withAlphaComponent(0.94).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 11, y: box.maxY - size.height - 6), withAttributes: attributes)
        (instruction as NSString).draw(at: CGPoint(x: box.minX + 11, y: box.minY + 6), withAttributes: detail)
    }

    private func global(_ event: NSEvent) -> CGPoint {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
    override func mouseEntered(with event: NSEvent) { selector?.mouseMoved(to: global(event)) }
    override func mouseMoved(with event: NSEvent) { selector?.mouseMoved(to: global(event)) }
}
