import AppKit

final class Editor: CaptureEditorWindow, NSMenuItemValidation {
    let canvas: AnnotationCanvas
    private var toolButtons: [ToolbarButton] = []
    private let color = NSColorWell()
    private lazy var moreColors = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)!,
                                           target: self, action: #selector(showColorPanel))
    private let textInspector = TextInspector()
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
        color.colorWellStyle = .minimal
        color.color = canvas.currentColor
        color.toolTip = "Couleur de l’annotation"
        color.setAccessibilityLabel("Couleur de l’annotation")
        color.target = self
        color.action = #selector(changeColor)
        color.widthAnchor.constraint(equalToConstant: 20).isActive = true
        color.heightAnchor.constraint(equalToConstant: 20).isActive = true
        moreColors.isBordered = false
        moreColors.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        moreColors.contentTintColor = AppPalette.secondary
        moreColors.toolTip = "Ouvrir le nuancier macOS"
        moreColors.setAccessibilityLabel("Ouvrir le nuancier macOS")
        moreColors.widthAnchor.constraint(equalToConstant: 18).isActive = true
        moreColors.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let swatches = NSStackView(views: [color, moreColors])
        swatches.alignment = .centerY
        swatches.spacing = 1
        swatches.edgeInsets = NSEdgeInsets(top: 0, left: 3, bottom: 0, right: 0)

        for button in [undoButton, redoButton, deleteButton] { button.showsTitle = false }
        let edits = NSStackView(views: [undoButton, redoButton, deleteButton])
        edits.spacing = 1
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [group, swatches, divider, edits, spacer, saveButton, copyButton])
        bar.alignment = .centerY
        bar.distribution = .fill
        bar.spacing = 9
        copyButton.widthAnchor.constraint(equalToConstant: 86).isActive = true
        pixels.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pixels.textColor = AppPalette.secondary
        status.font = .systemFont(ofSize: 12)
        status.textColor = AppPalette.secondary
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [bar, textInspector, cropControls, canvas, status, pixels] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let footerBottom = bottomOfWorkspace(in: root)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            bar.heightAnchor.constraint(equalToConstant: 36),
            textInspector.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 2),
            textInspector.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor),
            textInspector.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 7),
            textInspector.heightAnchor.constraint(equalToConstant: 30),
            cropControls.leadingAnchor.constraint(equalTo: textInspector.leadingAnchor),
            cropControls.centerYAnchor.constraint(equalTo: textInspector.centerYAnchor),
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
        canvas.onSelectionChange = { [weak self] in self?.refresh() }
        observeDocument()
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

    @objc private func showColorPanel() { color.activate(true) }

    private func updateToolLabels() {
        let width = window?.contentView?.bounds.width ?? 820
        for button in toolButtons {
            button.showsTitle = width >= 1230 || (width >= 745 && button.tag == canvas.tool.rawValue)
        }
        saveButton.showsTitle = width >= 800
    }

    func windowDidResize(_ notification: Notification) { updateToolLabels() }

    private func refresh() {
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
        color.isEnabled = canvas.canChangeColor
        moreColors.isEnabled = canvas.canChangeColor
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
        if color.isActive { NSColorPanel.shared.orderOut(nil) }
        color.deactivate()
        canvas.document.onChange = nil
    }
}
