import AppKit

final class TextInspector: NSStackView, NSTextFieldDelegate {
    private let family = NSPopUpButton()
    private let sizeField = NSTextField()
    private let stepper = NSStepper()
    private let weight = NSPopUpButton()
    private lazy var familyWidth = family.widthAnchor.constraint(equalToConstant: 144)
    private lazy var weightWidth = weight.widthAnchor.constraint(equalToConstant: 99)
    private var labels: [NSTextField] = []
    private var toggles: [NSButton] = []
    private var format = TextFormat()
    private var listedFonts = false
    private var isCompact = false
    var onChange: ((TextFormat) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        alignment = .centerY
        spacing = 5
        setAccessibilityLabel("Mise en forme du texte")
        family.addItem(withTitle: "Système")
        family.target = self
        family.action = #selector(changeFamily)
        familyWidth.isActive = true
        family.setAccessibilityLabel("Police")
        family.toolTip = "Famille de police"
        sizeField.alignment = .right
        sizeField.delegate = self
        sizeField.widthAnchor.constraint(equalToConstant: 47).isActive = true
        sizeField.setAccessibilityLabel("Taille du texte")
        sizeField.toolTip = "Taille en pixels de l’image"
        stepper.minValue = 1
        stepper.maxValue = 65535
        stepper.increment = 1
        stepper.target = self
        stepper.action = #selector(stepSize)
        stepper.setAccessibilityLabel("Ajuster la taille du texte")
        for choice in TextWeight.allCases { weight.addItem(withTitle: choice.title) }
        weightWidth.isActive = true
        weight.setAccessibilityLabel("Graisse")
        weight.toolTip = "Graisse de la police"
        weight.target = self
        weight.action = #selector(changeWeight)
        for control in [family, sizeField, stepper, weight] { control.controlSize = .small }

        func label(_ value: String) -> NSTextField {
            let field = NSTextField(labelWithString: value)
            field.font = .systemFont(ofSize: 11)
            field.textColor = AppPalette.secondary
            labels.append(field)
            return field
        }
        for view in [label("Police"), family, label("Taille"), sizeField, stepper, label("px"), label("Graisse"), weight] {
            addArrangedSubview(view)
        }
        setCustomSpacing(12, after: family)
        setCustomSpacing(12, after: weight)
        let traits = [("bold", "Gras"), ("italic", "Italique"), ("underline", "Souligné"), ("strikethrough", "Barré")]
        for (index, trait) in traits.enumerated() {
            let button = ToolbarButton(trait.1, symbol: trait.0, style: .tool, help: trait.1,
                                       target: self, action: #selector(changeTrait(_:)))
            button.showsTitle = false
            button.tag = index
            toggles.append(button)
            addArrangedSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setCompact(_ compact: Bool) {
        guard compact != isCompact else { return }
        isCompact = compact
        for label in labels { label.isHidden = compact }
        familyWidth.constant = compact ? 116 : 144
        weightWidth.constant = compact ? 87 : 99
        spacing = compact ? 3 : 5
        setCustomSpacing(compact ? 5 : 12, after: family)
        setCustomSpacing(compact ? 5 : 12, after: weight)
    }

    private func loadFontFamilies() {
        guard !listedFonts else { return }
        listedFonts = true
        let names = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        family.removeAllItems()
        family.addItem(withTitle: "Système")
        for name in names { family.addItem(withTitle: name); family.lastItem?.representedObject = name }
    }

    private func selectFamily() {
        guard let name = format.family else { family.selectItem(at: 0); return }
        if family.indexOfItem(withRepresentedObject: name) == -1 {
            family.addItem(withTitle: name)
            family.lastItem?.representedObject = name
        }
        family.selectItem(at: family.indexOfItem(withRepresentedObject: name))
    }

    func show(_ next: TextFormat, enabled: Bool) {
        let sizeChanged = next.size != format.size
        format = next
        if enabled { loadFontFamilies() }
        selectFamily()
        weight.selectItem(withTitle: next.weight.title)
        if sizeField.currentEditor() == nil || sizeChanged {
            sizeField.stringValue = Double(next.size).formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        }
        stepper.doubleValue = next.size
        let states = [next.weight.isBold, next.italic, next.underline, next.strikethrough]
        for (button, state) in zip(toggles, states) { button.state = state ? .on : .off }
        for control in [family, weight, sizeField, stepper] as [NSControl] { control.isEnabled = enabled }
        for button in toggles { button.isEnabled = enabled }
    }

    @objc private func changeFamily() {
        format.family = family.selectedItem?.representedObject as? String
        onChange?(format)
    }

    @objc private func changeWeight() {
        format.weight = TextWeight.allCases[weight.indexOfSelectedItem]
        onChange?(format)
    }

    @objc private func changeTrait(_ button: NSButton) {
        switch button.tag {
        case 0: format.weight = button.state == .on ? .bold : .regular
        case 1: format.italic = button.state == .on
        case 2: format.underline = button.state == .on
        default: format.strikethrough = button.state == .on
        }
        onChange?(format)
    }

    @objc private func stepSize() {
        format.size = stepper.doubleValue
        onChange?(format)
    }

    func finishSizeEditing() {
        if let editor = sizeField.currentEditor() { applySize(editor.string) }
    }

    func controlTextDidEndEditing(_ notification: Notification) { applySize(sizeField.stringValue) }

    private func applySize(_ value: String) {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let size = Double(raw), size.isFinite, size > 0, size <= stepper.maxValue else {
            NSSound.beep()
            sizeField.doubleValue = format.size
            sizeField.currentEditor()?.string = sizeField.stringValue
            return
        }
        guard size != format.size else { return }
        format.size = size
        onChange?(format)
    }
}
