import AppKit
import ScreenCaptureKit

struct CaptureWindow: Equatable {
    let id: CGWindowID
    let frame: CGRect

    static func visible(from info: [[String: Any]], desktopTop: CGFloat, excluding pid: pid_t) -> [Self] {
        let panelLayers = 0...Int(CGWindowLevelForKey(.modalPanelWindow))
        let menuLayers = [CGWindowLevelForKey(.mainMenuWindow), CGWindowLevelForKey(.statusWindow),
                          CGWindowLevelForKey(.popUpMenuWindow)].map(Int.init)
        return info.compactMap { row in
            guard let owner = row[kCGWindowOwnerPID as String] as? NSNumber, owner.int32Value != pid,
                  let layer = row[kCGWindowLayer as String] as? Int, panelLayers.contains(layer) || menuLayers.contains(layer),
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let number = row[kCGWindowNumber as String] as? NSNumber,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
                  rect.width >= 2, rect.height >= 2 else { return nil }
            let frame = CGRect(x: rect.minX, y: desktopTop - rect.maxY, width: rect.width, height: rect.height)
            return Self(id: number.uint32Value, frame: frame)
        }
    }

    func isTitleBar(at point: CGPoint) -> Bool {
        frame.maxY - point.y < min(36, frame.height * 0.15)
    }
}

struct CaptureTarget: Equatable {
    enum Kind: String { case window = "Fenêtre", pane = "Zone", screen = "Écran" }
    let kind: Kind
    let rect: CGRect

    static func at(_ point: CGPoint, window: CaptureWindow?, panes: [CGRect], displays: [CaptureDisplay],
                   singleDisplay: Bool) -> Self? {
        guard let screen = displays.first(where: { $0.frame.contains(point) }) else { return nil }
        guard let window else { return Self(kind: .screen, rect: screen.frame) }
        var rect = window.frame
        var kind = Kind.window
        if !window.isTitleBar(at: point) {
            // The thumbnail uses a top-left origin, while AppKit's screen coordinates start at the bottom.
            let unitPoint = CGPoint(x: (point.x - rect.minX) / rect.width, y: (rect.maxY - point.y) / rect.height)
            if let pane = panes.first(where: { $0.contains(unitPoint) }) {
                rect = CGRect(x: rect.minX + pane.minX * rect.width, y: rect.maxY - pane.maxY * rect.height,
                              width: pane.width * rect.width, height: pane.height * rect.height)
                kind = .pane
            }
        }
        let visible = singleDisplay ? rect.integral.intersection(screen.frame) :
            displays.reduce(CGRect.null) { $0.union($1.frame.intersection(rect.integral)) }
        guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { return nil }
        return Self(kind: kind, rect: visible)
    }
}

/// Keeps only divider coordinates between mouse events. Thumbnails are scoped to one window and one capture gesture.
@MainActor final class WindowSuggestions {
    private let displays: [CaptureDisplay]
    private let singleDisplay: Bool
    private let desktopTop: CGFloat
    private let onUpdate: () -> Void
    private var windows: [CaptureWindow] = []
    private var lastRefresh = -Double.infinity
    private var shareable: SCShareableContent?
    private var cached: [CGWindowID: (size: CGSize, panes: [CGRect])] = [:]
    private var loading: CaptureWindow?
    private var task: Task<Void, Never>?

    init(displays: [CaptureDisplay], singleDisplay: Bool, onUpdate: @escaping () -> Void) {
        self.displays = displays
        self.singleDisplay = singleDisplay
        self.onUpdate = onUpdate
        desktopTop = (displays.first { $0.id == CGMainDisplayID() } ?? displays.first)?.frame.maxY ?? 0
    }

    func target(at point: CGPoint) -> CaptureTarget? {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRefresh > 0.65 {
            lastRefresh = now
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
            windows = CaptureWindow.visible(from: rows ?? [], desktopTop: desktopTop, excluding: ProcessInfo.processInfo.processIdentifier)
        }
        let window = windows.first { $0.frame.contains(point) }
        let panes = window.flatMap { window -> [CGRect]? in
            guard let entry = cached[window.id], entry.size == window.frame.size else { return nil }
            return entry.panes
        }
        let needsPreview = window.map { !$0.isTitleBar(at: point) && $0.frame.width >= 192 && $0.frame.height >= 120 } ?? false
        request(panes == nil && needsPreview ? window : nil)
        return CaptureTarget.at(point, window: window, panes: panes ?? [], displays: displays, singleDisplay: singleDisplay)
    }

    func cancel() {
        task?.cancel()
        task = nil
        loading = nil
    }

    private func request(_ window: CaptureWindow?) {
        guard window != loading else { return }
        cancel()
        guard let window else { return }
        loading = window
        task = Task { [weak self] in
            // Moving across several windows should not acquire a thumbnail of each one.
            try? await Task.sleep(nanoseconds: 85_000_000)
            guard !Task.isCancelled, let self else { return }
            var panes: [CGRect] = []
            do {
                if shareable?.windows.contains(where: { $0.windowID == window.id }) != true {
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    try Task.checkCancellation()
                    shareable = content
                }
                if let source = shareable?.windows.first(where: { $0.windowID == window.id }) {
                    panes = try await WindowPaneDetector.capture(source, size: window.frame.size)
                }
            } catch {
                // ScreenCaptureKit may decline a protected window. Its on-screen bounds still work.
            }
            guard !Task.isCancelled, loading == window else { return }
            cached[window.id] = (window.frame.size, panes)
            loading = nil
            task = nil
            onUpdate()
        }
    }
}
