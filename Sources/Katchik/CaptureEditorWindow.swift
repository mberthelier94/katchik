import AppKit
import SwiftUI

/// The photo tools and the movie player take turns in the same window and share its recent-captures strip.
class CaptureEditorWindow: NSWindowController, NSWindowDelegate {
    private var strip: NSHostingView<RecentCaptures>?
    private(set) var historyID: String?
    var onClose: (() -> Void)?

    init(mediaSize: CGSize, recent: RecentCaptures?, reusing previous: NSWindow? = nil) {
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let trayHeight = recent == nil ? 0 : RecentCaptures.height
        let window: NSWindow
        if let previous {
            window = previous
            let size = window.contentRect(forFrameRect: window.frame).size
            window.contentView = NSView(frame: CGRect(origin: .zero, size: size))
        } else {
            let width = min(visible.width, max(820, min(mediaSize.width + 40, 1000)))
            let height = min(visible.height - 36, max(380, min(mediaSize.height + 120, 720)) + trayHeight)
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Éditeur · Katchik"
            window.titlebarAppearsTransparent = true
            window.backgroundColor = AppPalette.paper
            window.isReleasedWhenClosed = false
        }
        window.contentMinSize = CGSize(width: min(680, visible.width), height: 270 + trayHeight)
        historyID = recent?.current.id
        super.init(window: window)
        window.delegate = self
        if let recent, let root = window.contentView {
            let strip = NSHostingView(rootView: recent)
            self.strip = strip
            strip.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(strip)
            NSLayoutConstraint.activate([
                strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                strip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                strip.heightAnchor.constraint(equalToConstant: RecentCaptures.height)
            ])
        }
        if previous == nil {
            window.center()
            window.setFrameAutosaveName("DeclicEditor")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func bottomOfWorkspace(in root: NSView) -> NSLayoutYAxisAnchor { strip?.topAnchor ?? root.bottomAnchor }

    func showRecent(_ recent: RecentCaptures) {
        historyID = recent.current.id
        strip?.rootView = recent
    }

    func finishEditing() {}

    func leaveDocument() { finishEditing() }

    func takeWindow() -> NSWindow? {
        guard let window else { return nil }
        leaveDocument()
        window.makeFirstResponder(nil)
        window.delegate = nil
        self.window = nil
        return window
    }

    func windowWillClose(_ notification: Notification) {
        leaveDocument()
        onClose?()
    }
}
