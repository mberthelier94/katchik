import AppKit

final class Editor: CaptureEditorWindow, NSMenuItemValidation {
    let canvas: AnnotationCanvas
    private var toolButtons: [ToolbarButton] = []
    private let color = NSColorWell()
    private let colorLabel = NSTextField(labelWithString: "Couleur")
    private let swatches = NSStackView()
    private lazy var moreColors = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)!,
                                           target: self, action: #selector(showColorPanel))
    private let textInspector = TextInspector()
    private let adjustmentInspector = AdjustmentInspector()
    private let numberColor = NSColorWell()
    private let numberControls = NSStackView()
    private lazy var automaticInk = NSButton(checkboxWithTitle: "Auto", target: self, action: #selector(toggleAutomaticInk))
    private lazy var cropControls: NSStackView = {
        let apply = ToolbarButton("Appliquer", symbol: "checkmark", style: .primary, help: "Valider le cadre (Entrée)",
                                  target: self, action: #selector(applyCrop))
        let cancel = ToolbarButton("Annuler", symbol: "xmark", style: .secondary, help: "Annuler le cadrage (Échap)",
                                   target: self, action: #selector(cancelCrop))
        let reset = ToolbarButton("Cadre original", symbol: "arrow.uturn.backward", style: .plain, help: "Rétablir les bords de la prise",
                                  target: self, action: #selector(restoreCrop))
        let controls = NSStackView(views: [apply, cancel, reset])
        controls.spacing = 8
        return controls
    }()
    private var copyFeedback: Task<Void, Never>?
    private lazy var undoButton = ToolbarButton("Annuler", symbol: "arrow.uturn.backward", style: .plain,
        help: "Annuler (⌘Z)", target: self, action: #selector(undo(_:)))
    private lazy var redoButton = ToolbarButton("Rétablir", symbol: "arrow.uturn.forward", style: .plain,
        help: "Rétablir (⇧⌘Z)", target: self, action: #selector(redo(_:)))
    private lazy var deleteButton = ToolbarButton("Supprimer", symbol: "trash", style: .plain,
        help: "Supprimer l’annotation (⌫)", target: self, action: #selector(deleteAnnotation(_:)))
    private lazy var copyButton = ToolbarButton("Copier", symbol: "doc.on.doc", style: .primary,
        help: "Copier l’image (⌘C)", target: self, action: #selector(copy(_:)))
    private lazy var saveButton = ToolbarButton("Enregistrer", symbol: "arrow.down.to.line", style: .secondary,
        help: "Enregistrer le PNG dans Téléchargements (⌘S)", target: self, action: #selector(saveCapture(_:)))
    private let status = NSTextField(labelWithString: "")
    private let pixels = NSTextField(labelWithString: "")
    private let pasteboard: NSPasteboard
    private let downloads: () throws -> URL
    var onDocumentChange: ((ImageDocument) throws -> Void)?

    convenience init(image: CGImage, pasteboard: NSPasteboard = .general,
                     downloads: @escaping () throws -> URL = ImageOutput.downloadsDirectory) {
        self.init(document: ImageDocument(image), recent: nil, pasteboard: pasteboard, downloads: downloads)
    }

    init(document: ImageDocument, recent: RecentCaptures?, pasteboard: NSPasteboard,
         downloads: @escaping () throws -> URL, reusing previous: NSWindow? = nil) {
        self.pasteboard = pasteboard
        self.downloads = downloads
        canvas = AnnotationCanvas(document: document)
        let image = document.original
        super.init(mediaSize: CGSize(width: image.width, height: image.height), recent: recent, reusing: previous)
        if let root = window?.contentView { build(in: root) }
        window?.makeFirstResponder(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func build(in root: NSView) {
        let group = ToolGroup()
        toolButtons = DrawingTool.toolbarOrder.map { tool in
            let hint = tool == .selection ? "Sélectionner une annotation (V)" : tool.title
            let button = ToolbarButton(tool.title, symbol: tool.symbol, style: .tool, help: hint,
                                       target: self, action: #selector(selectTool(_:)))
            button.tag = tool.rawValue
            return button
        }
        let toolRow = NSStackView(views: toolButtons)
        toolRow.spacing = 2
        toolRow.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(toolRow)
        group.setAccessibilityRole(.group)
        group.setAccessibilityLabel("Outils d’annotation")
        NSLayoutConstraint.activate([
            toolRow.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 3),
            toolRow.trailingAnchor.constraint(equalTo: group.trailingAnchor, constant: -3),
            toolRow.centerYAnchor.constraint(equalTo: group.centerYAnchor),
            group.heightAnchor.constraint(equalToConstant: 36)
        ])
        let numberLabel = NSTextField(labelWithString: "Numéro")
        for label in [colorLabel, numberLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = AppPalette.secondary
        }
        for well in [color, numberColor] {
            well.colorWellStyle = .minimal
            well.target = self
            well.widthAnchor.constraint(equalToConstant: 22).isActive = true
            well.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        color.action = #selector(changeColor)
        numberColor.action = #selector(changeNumberColor)
        numberColor.toolTip = "Couleur du numéro de l’étape"
        numberColor.setAccessibilityLabel("Couleur du numéro de l’étape")
        automaticInk.controlSize = .small
        automaticInk.font = .systemFont(ofSize: 11)
        automaticInk.toolTip = "Choisir automatiquement un numéro clair ou foncé selon la couleur du cercle"
        automaticInk.setAccessibilityLabel("Couleur automatique du numéro")
        numberControls.spacing = 5
        numberControls.alignment = .centerY
        for view in [numberLabel, numberColor, automaticInk] { numberControls.addArrangedSubview(view) }
        moreColors.isBordered = false
        moreColors.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        moreColors.contentTintColor = AppPalette.secondary
        moreColors.toolTip = "Ouvrir le nuancier macOS"
        moreColors.setAccessibilityLabel("Ouvrir le nuancier macOS")
        moreColors.widthAnchor.constraint(equalToConstant: 18).isActive = true
        moreColors.heightAnchor.constraint(equalToConstant: 28).isActive = true
        for view in [colorLabel, color, moreColors] { swatches.addArrangedSubview(view) }
        swatches.alignment = .centerY
        swatches.spacing = 1
        swatches.setCustomSpacing(6, after: colorLabel)

        for button in [undoButton, redoButton, deleteButton] { button.showsTitle = false }
        let edits = NSStackView(views: [undoButton, redoButton, deleteButton])
        edits.spacing = 1
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [group, spacer, saveButton, copyButton])
        bar.alignment = .centerY
        bar.distribution = .fill
        bar.spacing = 9
        let flexibleSpace = NSView()
        flexibleSpace.setContentHuggingPriority(.init(1), for: .horizontal)
        let options = NSStackView(views: [swatches, textInspector, adjustmentInspector, numberControls,
                                           cropControls, flexibleSpace, divider, edits])
        options.spacing = 10
        options.alignment = .centerY
        options.setAccessibilityRole(.group)
        options.setAccessibilityLabel("Options de l’annotation")
        copyButton.widthAnchor.constraint(equalToConstant: 86).isActive = true
        pixels.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pixels.textColor = AppPalette.secondary
        status.font = .systemFont(ofSize: 12)
        status.textColor = AppPalette.secondary
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [bar, options, canvas, status, pixels] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let footerBottom = bottomOfWorkspace(in: root)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            bar.heightAnchor.constraint(equalToConstant: 36),
            options.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 2),
            options.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            options.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
            options.heightAnchor.constraint(equalToConstant: 32),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 45),
            canvas.bottomAnchor.constraint(equalTo: footerBottom, constant: -32),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 13),
            status.trailingAnchor.constraint(lessThanOrEqualTo: pixels.leadingAnchor, constant: -10),
            status.centerYAnchor.constraint(equalTo: pixels.centerYAnchor),
            pixels.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -13),
            pixels.bottomAnchor.constraint(equalTo: footerBottom, constant: -8)
        ])
        textInspector.onChange = { [weak self] format in self?.canvas.changeFormat(format) }
        adjustmentInspector.onChange = { [weak self] value, commit in self?.canvas.changeAdjustment(to: value, commit: commit) }
        canvas.onSelectionChange = { [weak self] in self?.refresh() }
        observeDocument()
        root.layoutSubtreeIfNeeded()
        refreshAdjustment()
    }

    func display(_ document: ImageDocument, recent: RecentCaptures) {
        finishEditing()
        clearCopyFeedback()
        window?.makeFirstResponder(canvas)
        canvas.document.onChange = nil
        canvas.display(document)
        showRecent(recent)
        observeDocument()
    }

    private func observeDocument() {
        canvas.document.onChange = { [weak self] edit in
            guard let self else { return }
            self.clearCopyFeedback()
            self.canvas.documentDidChange(edit)
            self.refresh()
            do { try self.onDocumentChange?(self.canvas.document) }
            catch { self.status.stringValue = "Historique · \(error.localizedDescription)" }
        }
        refresh()
    }

    @objc private func selectTool(_ button: ToolbarButton) {
        guard let tool = DrawingTool(rawValue: button.tag) else { return }
        textInspector.finishSizeEditing()
        canvas.select(tool)
        window?.makeFirstResponder(canvas)
    }

    @objc private func applyCrop() { canvas.finishCrop(apply: true); window?.makeFirstResponder(canvas) }
    @objc private func cancelCrop() { canvas.finishCrop(apply: false); window?.makeFirstResponder(canvas) }
    @objc private func restoreCrop() { canvas.restoreCropFrame(); window?.makeFirstResponder(canvas) }

    @objc private func changeColor() { canvas.changeColor(color.color) }

    @objc private func changeNumberColor() { canvas.changeStepNumberColor(numberColor.color) }
    @objc private func toggleAutomaticInk() {
        canvas.changeStepNumberColor(automaticInk.state == .on ? nil : numberColor.color)
    }

    @objc private func showColorPanel() { color.activate(true) }

    private func updateToolLabels() {
        let width = window?.contentView?.bounds.width ?? 820
        for button in toolButtons {
            button.showsTitle = width >= 1080 || button.tag == canvas.tool.rawValue
        }
        textInspector.setCompact(width < 910)
    }

    func windowDidResize(_ notification: Notification) {
        updateToolLabels()
        window?.contentView?.layoutSubtreeIfNeeded()
        refreshAdjustment()
    }

    private func refreshAdjustment() {
        let adjustment = canvas.adjustment
        adjustmentInspector.isHidden = adjustment == nil
        if let adjustment {
            let value = canvas.adjustmentValue
            adjustmentInspector.show(adjustment, value: value, range: canvas.range(for: adjustment))
        }
        let step = adjustment == .stepDiameter
        let hadActiveColorWell = color.isActive || numberColor.isActive
        numberControls.isHidden = !step
        if step {
            let custom = canvas.stepNumberColor
            let ink = custom ?? NSColor(cgColor: automaticStepInk(on: canvas.currentColor.cgColor)) ?? .white
            if numberColor.color != ink { numberColor.color = ink }
            automaticInk.state = custom == nil ? .on : .off
        } else if numberColor.isActive { numberColor.deactivate() }
        colorLabel.stringValue = step ? "Cercle" : "Couleur"
        color.toolTip = step ? "Couleur du cercle" : "Couleur de l’annotation"
        color.setAccessibilityLabel(color.toolTip)
        swatches.isHidden = !canvas.canChangeColor
        if swatches.isHidden && color.isActive { color.deactivate() }
        if hadActiveColorWell && !color.isActive && !numberColor.isActive { NSColorPanel.shared.orderOut(nil) }
    }

    private func refresh() {
        adjustmentInspector.discardPendingChange()
        canvas.needsDisplay = true
        for button in toolButtons {
            button.state = button.tag == canvas.tool.rawValue ? .on : .off
        }
        updateToolLabels()
        let cropping = canvas.tool == .crop
        cropControls.isHidden = !cropping
        let size = (canvas.cropSelection?.rect ?? canvas.document.cropRect).size
        pixels.stringValue = "\(Int(size.width)) × \(Int(size.height)) px"
        textInspector.isHidden = !canvas.canFormatText
        undoButton.isEnabled = canvas.document.canUndo
        redoButton.isEnabled = canvas.document.canRedo
        deleteButton.isEnabled = !canvas.selectedIndices.isEmpty
        refreshAdjustment()
        if color.color != canvas.currentColor { color.color = canvas.currentColor }
        textInspector.show(canvas.currentFormat, enabled: canvas.canFormatText)
        if canvas.selectedIndices.count > 1 {
            status.stringValue = canvas.linkableSelection == nil
                ? "\(canvas.selectedIndices.count) annotations sélectionnées · Glissez pour déplacer. ⌫ pour supprimer."
                : "Étape et texte sélectionnés · Glissez pour déplacer. Clic droit pour lier la légende."
            return
        }
        if let index = canvas.selectedIndex, canvas.document.link(at: index) != nil {
            status.stringValue = "Étape et légende liées · Glissez pour les déplacer. Clic droit pour dissocier."
            return
        }
        if canvas.selectedAnnotation?.tool == .step {
            status.stringValue = canvas.tool == .step
                ? "Tapez une légende ou cliquez pour placer la prochaine étape."
                : "Tapez pour ajouter une légende à côté du numéro."
            return
        }
        if canvas.selectedAnnotation != nil {
            status.stringValue = "Glissez une poignée pour redimensionner. ⌫ pour supprimer."
            return
        }
        switch canvas.tool {
        case .crop: status.stringValue = "Tracez un cadre ou ajustez ses poignées. Entrée pour appliquer, Échap pour annuler."
        case .selection: status.stringValue = "Cliquez, tracez un cadre de sélection ou ajoutez des annotations avec Maj-clic."
        case .rectangle: status.stringValue = "Glissez pour tracer un rectangle."
        case .oval: status.stringValue = "Glissez pour tracer un ovale."
        case .text: status.stringValue = "Cliquez pour écrire, puis validez avec Entrée."
        case .arrow: status.stringValue = "Glissez de la base vers la pointe de la flèche."
        case .blur: status.stringValue = "Glissez pour flouter une zone de l’image."
        case .highlighter: status.stringValue = "Glissez sur le texte ou l’élément à surligner."
        case .step: status.stringValue = "Cliquez pour placer la prochaine étape."
        }
    }

    override func finishEditing() {
        textInspector.finishSizeEditing()
        canvas.finishText()
    }

    @objc func undo(_ sender: Any?) { finishEditing(); canvas.finishCrop(apply: false); canvas.document.undo() }
    @objc func redo(_ sender: Any?) { finishEditing(); canvas.finishCrop(apply: false); canvas.document.redo() }
    @objc func deleteAnnotation(_ sender: Any?) {
        textInspector.finishSizeEditing()
        canvas.deleteSelection()
        window?.makeFirstResponder(canvas)
    }

    @objc func copy(_ sender: Any?) {
        finishEditing()
        canvas.finishCrop(apply: true)
        do {
            try ImageOutput.copy(canvas.document.rendered(), to: pasteboard)
            copyFeedback?.cancel()
            copyButton.setContent("Copié", symbol: "checkmark")
            status.stringValue = "Image copiée dans le presse-papiers."
            if window?.isKeyWindow == true {
                NSAccessibility.post(element: copyButton, notification: .announcementRequested,
                                     userInfo: [.announcement: status.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
            copyFeedback = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled else { return }
                self?.clearCopyFeedback()
            }
        } catch { presentError(error) }
    }

    private func clearCopyFeedback() {
        guard copyFeedback != nil else { return }
        copyFeedback?.cancel()
        copyFeedback = nil
        copyButton.setContent("Copier", symbol: "doc.on.doc")
    }

    @objc func saveCapture(_ sender: Any?) {
        finishEditing()
        canvas.finishCrop(apply: true)
        do {
            let file = try ImageOutput.save(canvas.document.rendered(), into: downloads())
            status.stringValue = "Enregistré dans Téléchargements · \(file.lastPathComponent)"
            status.toolTip = file.path
        } catch { presentError(error) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)): return canvas.document.canUndo
        case #selector(redo(_:)): return canvas.document.canRedo
        case #selector(deleteAnnotation(_:)): return !canvas.selectedIndices.isEmpty
        default: return true
        }
    }

    func windowDidResignKey(_ notification: Notification) { finishEditing() }

    override func leaveDocument() {
        finishEditing()
        clearCopyFeedback()
        if color.isActive || numberColor.isActive { NSColorPanel.shared.orderOut(nil) }
        color.deactivate()
        numberColor.deactivate()
        canvas.document.onChange = nil
    }
}
