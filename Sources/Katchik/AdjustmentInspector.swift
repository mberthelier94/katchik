import AppKit

private final class AnnotationSlider: NSSlider {
    private(set) var trackingMouse = false
    var trackingEnded: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        super.mouseDown(with: event)
        trackingMouse = false
        trackingEnded?()
    }
}

final class AdjustmentInspector: NSStackView {
    private let label = NSTextField(labelWithString: "")
    private let slider = AnnotationSlider()
    private let readout = NSTextField(labelWithString: "")
    private var kind: AnnotationAdjustment = .strokeWidth
    private var presentedValue: CGFloat = 0
    private var pendingValue: CGFloat?
    private var discardedGesture = false
    var onChange: ((_ value: CGFloat, _ commit: Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        alignment = .centerY
        spacing = 7
        label.font = .systemFont(ofSize: 11)
        label.textColor = AppPalette.secondary
        readout.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        readout.textColor = AppPalette.text
        readout.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        slider.controlSize = .small
        slider.isContinuous = true
        slider.trackFillColor = AppPalette.accent
        slider.widthAnchor.constraint(equalToConstant: 114).isActive = true
        slider.target = self
        slider.action = #selector(change)
        slider.trackingEnded = { [weak self] in
            guard let self else { return }
            if discardedGesture {
                discardedGesture = false
                slider.doubleValue = presentedValue
                return
            }
            guard let value = pendingValue else { return }
            pendingValue = nil
            onChange?(value, true)
        }
        for view in [label, slider, readout] { addArrangedSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func discardPendingChange() {
        guard slider.trackingMouse else { return }
        pendingValue = nil
        discardedGesture = true
    }

    func show(_ kind: AnnotationAdjustment, value: CGFloat, range: ClosedRange<CGFloat>) {
        guard !slider.trackingMouse || discardedGesture else { return }
        self.kind = kind
        presentedValue = value
        label.stringValue = kind.title
        slider.setAccessibilityLabel(kind.title)
        slider.toolTip = kind.title
        slider.minValue = range.lowerBound
        slider.maxValue = max(range.upperBound, range.lowerBound + 0.01)
        slider.isEnabled = range.upperBound > range.lowerBound
        slider.altIncrementValue = kind == .strokeWidth ? 0.5 : 1
        slider.doubleValue = value
        showValue(value)
    }

    private func showValue(_ value: CGFloat) {
        let number = Double(value).formatted(.number.grouping(.never).precision(.fractionLength(0...1)))
        readout.stringValue = "\(number) \(kind.unit)"
        slider.setAccessibilityValueDescription(readout.stringValue)
    }

    @objc private func change() {
        guard !discardedGesture else { return }
        let step: CGFloat = kind == .strokeWidth ? 0.5 : 1
        let snapped = (slider.doubleValue / step).rounded() * step
        let value = slider.doubleValue == presentedValue ? presentedValue : min(slider.maxValue, max(slider.minValue, snapped))
        showValue(value)
        if slider.trackingMouse { pendingValue = value }
        onChange?(value, !slider.trackingMouse)
    }
}
