import AppKit

enum AppPalette {
    private static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        let day = color(light), night = color(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
        }
    }

    static let paper = adaptive(0xFAF8F5, 0x242126)
    static let surface = adaptive(0xFFFFFF, 0x322E34)
    static let toolWell = adaptive(0xEEEAE6, 0x333037)
    static let line = adaptive(0xDAD5D0, 0x504A52)
    static let text = adaptive(0x302B31, 0xF5EFEA)
    static let secondary = adaptive(0x625B61, 0xC4BBC0)
    static let accent = adaptive(0xA23D26, 0xFFAB86)
    static let accentWash = adaptive(0xFBE6DB, 0x49332F)
    static let workspace = adaptive(0xE8E5E1, 0x1B191D)
    static let primary = adaptive(0x342E36, 0xF4EAE4)
    static let onPrimary = adaptive(0xFFFBF5, 0x302931)
    static let ink = color(0x342E36)
    static let onPrimaryAccent = adaptive(0xFFA782, 0xA23D26)
}

final class ToolGroup: NSView {
    override func draw(_ dirtyRect: NSRect) {
        AppPalette.toolWell.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

/// A native button with the same hit area and focus ring in its compact and labelled presentations.
final class ToolbarButton: NSButton {
    enum Style { case plain, tool, primary, secondary }
    private let style: Style
    private var symbolName: String
    private var tracking: NSTrackingArea?
    private var hovered = false
    var showsTitle = true { didSet { if oldValue != showsTitle { invalidateIntrinsicContentSize(); needsDisplay = true } } }

    init(_ title: String, symbol: String, style: Style, help: String, target: AnyObject?, action: Selector) {
        self.style = style
        symbolName = symbol
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        setButtonType(style == .tool ? .pushOnPushOff : .momentaryChange)
        isBordered = false
        focusRingType = .exterior
        self.font = .systemFont(ofSize: 12, weight: .semibold)
        toolTip = help
        setAccessibilityLabel(title)
        setAccessibilityHelp(help)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setContent(_ label: String, symbol: String) {
        title = label
        symbolName = symbol
        setAccessibilityLabel(label)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let width = showsTitle ? ceil((title as NSString).size(withAttributes: [.font: font!]).width) + 43 : 32
        return NSSize(width: width, height: style == .tool ? 30 : 32)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = style == .tool && state == .on
        let box = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        var foreground = AppPalette.text
        switch style {
        case .primary:
            AppPalette.primary.setFill(); path.fill()
            foreground = AppPalette.onPrimary
        case .secondary:
            AppPalette.surface.setFill(); path.fill()
            AppPalette.line.setStroke(); path.lineWidth = 1; path.stroke()
        case .tool where selected:
            AppPalette.surface.setFill(); path.fill()
            AppPalette.line.setStroke(); path.lineWidth = 1; path.stroke()
            foreground = AppPalette.accent
        default:
            foreground = AppPalette.secondary
        }
        if isEnabled && (isHighlighted || hovered) {
            foreground.withAlphaComponent(isHighlighted ? 0.16 : 0.085).setFill()
            path.fill()
        }
        if !isEnabled { foreground = .disabledControlTextColor }
        let attributes: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: foreground]
        let labelSize = showsTitle ? (title as NSString).size(withAttributes: attributes) : .zero
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(.init(paletteColors: [foreground]))
        if let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(iconConfig) {
            let ratio = min(16 / max(1, icon.size.width), 16 / max(1, icon.size.height))
            let size = NSSize(width: icon.size.width * ratio, height: icon.size.height * ratio)
            let groupWidth = 16 + (showsTitle ? 6 + labelSize.width : 0)
            let start = bounds.midX - groupWidth / 2
            let pos = NSRect(x: start + (16 - size.width) / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            icon.draw(in: pos, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if showsTitle {
                (title as NSString).draw(at: NSPoint(x: start + 22, y: bounds.midY - labelSize.height / 2), withAttributes: attributes)
            }
        }
    }
}
