import AppKit

final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
        case drawing(CGPoint)
        case resizing(index: Int, original: Annotation, start: CGPoint, handle: ResizeHandle)
        case marquee(start: CGPoint, base: IndexSet)
        case moving(start: CGPoint, hit: Int)
    }

    private(set) var document: ImageDocument
    private(set) var tool: DrawingTool
    private(set) var selectedIndices = IndexSet()
    private(set) var selectedIndex: Int? {
        get { selectedIndices.count == 1 ? selectedIndices.first : nil }
        set { selectedIndices = newValue.map { IndexSet(integer: $0) } ?? IndexSet() }
    }
    var onSelectionChange: (() -> Void)?
    private var ink = NSColor(srgbRed: 0.84, green: 0.25, blue: 0.16, alpha: 1)
    private var markerInk = NSColor(srgbRed: 1, green: 0.83, blue: 0.08, alpha: 1)
    private var preferredAdjustments: [DrawingTool: CGFloat] = [:]
    private var preferredNumberColor: NSColor?
    private var preferredText: TextFormat?
    private var drag: Drag?
    private var preview: Annotation?
    private var marquee: CGRect?
    private var movement: [LayerChange] = []
    private var markerPoints: [CGPoint] = []
    private var field: NSTextField?
    private(set) var cropSelection: CropSelection?
    private var captionStep: Int?
    private var editingIndex: Int?
    private var textOrigin = CGPoint.zero
    private var textRightEdge: CGFloat?
    private var editingFormat = TextFormat()
    private var editingColor = NSColor.textColor

    init(document: ImageDocument) {
        self.document = document
        tool = document.annotations.isEmpty ? .rectangle : .selection
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Image à annoter")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func display(_ next: ImageDocument) {
        discardDrag()
        selectedIndex = nil
        cropSelection = nil
        document = next
        tool = next.annotations.isEmpty ? .rectangle : .selection
        selectionChanged()
    }


    private var visibleBounds: CGRect { cropSelection == nil ? document.cropRect : document.bounds }

    var imageFrame: CGRect {
        let area = bounds.insetBy(dx: 20, dy: 20)
        guard area.width > 0, area.height > 0 else { return .zero }
        let size = visibleBounds.size
        let ratio = min(2, area.width / size.width, area.height / size.height)
        let width = size.width * ratio
        let height = size.height * ratio
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    private var scale: CGFloat { imageFrame.width / visibleBounds.width }
    var selectedAnnotation: Annotation? {
        guard let selectedIndex, document.annotations.indices.contains(selectedIndex) else { return nil }
        return document.annotations[selectedIndex]
    }
    private var nextFormat: TextFormat {
        preferredText ?? TextFormat(size: max(1, min((20 / (scale > 0 ? scale : 1)).rounded(), document.bounds.height * 0.75)))
    }
    var currentFormat: TextFormat { field != nil ? editingFormat : selectedAnnotation?.textFormat ?? nextFormat }
    var canFormatText: Bool { tool != .crop && (field != nil || tool == .text || selectedAnnotation?.textFormat != nil) }
    private var activeTool: DrawingTool { field != nil ? .text : selectedAnnotation?.tool ?? tool }
    var canChangeColor: Bool { selectedIndices.count <= 1 && activeTool != .crop && activeTool != .blur }
    var adjustment: AnnotationAdjustment? {
        selectedIndices.count <= 1 ? AnnotationAdjustment(tool: activeTool) : nil
    }

    private func nextValue(for tool: DrawingTool) -> CGFloat {
        let zoom = scale > 0 ? scale : 1
        let preferred = preferredAdjustments[tool]
        switch tool {
        case .arrow: return preferred ?? (7 / zoom).rounded() / 2
        case .rectangle, .oval: return preferred ?? (6 / zoom).rounded() / 2
        case .blur: return preferred ?? Annotation.defaultBlurRadius(for: document.bounds.size)
        case .highlighter: return preferred ?? Annotation.defaultHighlightOpacity * 100
        case .step: return min(preferred ?? (30 / zoom).rounded(), visibleBounds.width, visibleBounds.height)
        default: return 0
        }
    }

    var adjustmentValue: CGFloat {
        selectedAnnotation?.adjustmentValue(in: document.bounds) ?? nextValue(for: activeTool)
    }

    func range(for adjustment: AnnotationAdjustment) -> ClosedRange<CGFloat> {
        adjustment.range(in: visibleBounds, including: adjustmentValue, strokeLimit: selectedAnnotation?.maximumStrokeWidth)
    }

    func changeAdjustment(to value: CGFloat, commit: Bool) {
        guard let adjustment, value.isFinite else { return }
        let range = range(for: adjustment)
        let value = min(max(value, range.lowerBound), range.upperBound)
        if commit { preferredAdjustments[activeTool] = value }
        if let index = selectedIndex, let item = selectedAnnotation {
            let changed = item.adjusted(to: value, in: visibleBounds)
            if commit {
                preview = nil
                if value != adjustmentValue { document.replace(at: index, with: changed) }
            } else {
                preview = changed
            }
        }
        if commit { selectionChanged() } else { needsDisplay = true }
    }

    var stepNumberColor: NSColor? {
        if case let .step(_, _, _, ink)? = selectedAnnotation { return ink.flatMap(NSColor.init(cgColor:)) }
        return preferredNumberColor
    }

    func changeStepNumberColor(_ color: NSColor?) {
        guard adjustment == .stepDiameter else { return }
        preferredNumberColor = color
        if let index = selectedIndex, case let .step(center, fill, diameter, _)? = selectedAnnotation {
            document.replace(at: index, with: .step(center, fill, diameter, numberColor: color?.cgColor))
        }
        selectionChanged()
    }

    var currentColor: NSColor {
        if field != nil { return editingColor }
        if let color = selectedAnnotation?.color, let selectedColor = NSColor(cgColor: color) { return selectedColor }
        return activeTool == .highlighter ? markerInk : ink
    }

    private func selectionChanged() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        onSelectionChange?()
    }

    func documentDidChange(_ edit: AnnotationEdit) {
        discardDrag()
        for layer in edit.layers {
            switch (layer.before, layer.after) {
            case (nil, _?): selectedIndices.shift(startingAt: layer.index, by: 1)
            case (_?, nil):
                selectedIndices.remove(layer.index)
                selectedIndices.shift(startingAt: layer.index + 1, by: -1)
            default: break
            }
        }
        if edit.crop != nil { selectedIndex = nil }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func select(_ newTool: DrawingTool) {
        finishText()
        discardDrag()
        cropSelection = newTool == .crop ? CropSelection(rect: document.cropRect) : nil
        tool = newTool
        if newTool != .selection { selectedIndex = nil }
        selectionChanged()
    }

    func finishCrop(apply: Bool) {
        guard let draft = cropSelection else { return }
        select(.selection)
        if apply { document.setCrop(draft.rect) }
    }

    func restoreCropFrame() {
        guard tool == .crop else { return }
        cropSelection = CropSelection(rect: document.bounds)
        selectionChanged()
    }

    var linkableSelection: StepCaption? {
        guard selectedIndices.count == 2,
              let step = selectedIndices.first(where: { document.annotations[$0].tool == .step }),
              let caption = selectedIndices.first(where: { document.annotations[$0].tool == .text }),
              document.link(at: step) == nil, document.link(at: caption) == nil else { return nil }
        return StepCaption(step: step, caption: caption)
    }

    @objc func linkSelection(_ sender: Any?) {
        if let pair = linkableSelection { document.attachCaption(pair) }
    }

    @objc func detachCaption(_ sender: Any?) {
        guard let selectedIndex else { return }
        document.detachCaption(at: selectedIndex)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let local = convert(event.locationInWindow, from: nil)
        guard tool != .crop, imageFrame.contains(local), let index = hitAnnotation(at: imagePoint(local)) else {
            return super.menu(for: event)
        }
        let menu = NSMenu()
        if selectedIndices.contains(index), linkableSelection != nil {
            menu.addItem(withTitle: "Lier la légende à l’étape", action: #selector(linkSelection(_:)), keyEquivalent: "").target = self
            return menu
        }
        guard document.link(at: index) != nil else { return super.menu(for: event) }
        select(.selection)
        selectedIndex = index
        selectionChanged()
        menu.addItem(withTitle: "Dissocier la légende", action: #selector(detachCaption(_:)), keyEquivalent: "").target = self
        return menu
    }

    func changeFormat(_ format: TextFormat) {
        guard format.size.isFinite, format.size > 0 else { return }
        preferredText = format
        if field != nil {
            editingFormat = format
            positionField()
            styleField()
        } else if let index = selectedIndex, case let .text(value, point, color, old)? = selectedAnnotation, old != format {
            document.replace(at: index, with: Annotation.text(value, point, color, format).keptInside(visibleBounds))
        }
        selectionChanged()
    }

    func changeColor(_ color: NSColor) {
        guard canChangeColor else { return }
        if activeTool == .highlighter { markerInk = color }
        else { ink = color }
        if field != nil {
            editingColor = color
            styleField()
        } else if let index = selectedIndex, let annotation = selectedAnnotation {
            document.replace(at: index, with: annotation.colored(color.cgColor))
        }
        selectionChanged()
    }

    func deleteSelection() {
        let indices = selectedIndices
        guard !indices.isEmpty else { return }
        finishText(commit: false)
        discardDrag()
        selectedIndex = nil
        document.remove(at: indices)
        selectionChanged()
    }

    private var selectionItem: Annotation? {
        if selectedIndex != nil, let preview { return preview }
        if let index = selectedIndex, let moved = movement.first(where: { $0.index == index }) { return moved.after }
        return selectedAnnotation
    }

    private var draft: Annotation? {
        guard markerPoints.count >= 2, scale > 0 else { return preview }
        return .highlighter(markerPoints, markerInk.cgColor, 18 / scale, opacity: nextValue(for: .highlighter) / 100)
    }

    private func selectionFrame(for item: Annotation) -> CGRect {
        let box = item.bounds.intersection(visibleBounds)
        guard !box.isNull, !box.isEmpty else { return .zero }
        return viewRect(box)
    }

    private func viewRect(_ box: CGRect) -> CGRect {
        CGRect(x: imageFrame.minX + (box.minX - visibleBounds.minX) * scale,
               y: imageFrame.minY + (box.minY - visibleBounds.minY) * scale, width: box.width * scale, height: box.height * scale)
    }

    private func handles(for item: Annotation, in frame: CGRect) -> [ResizeHandle] {
        switch item.tool {
        case .arrow: return ResizeHandle.horizontal
        case .text, .step, .highlighter: return ResizeHandle.corners
        default: break
        }
        var result = ResizeHandle.corners
        if frame.height > 22 { result += ResizeHandle.horizontal }
        if frame.width > 22 { result += ResizeHandle.vertical }
        return result
    }

    private func handlePoint(_ handle: ResizeHandle, for item: Annotation, in frame: CGRect) -> CGPoint {
        if case let .arrow(tail, tip, _, _) = item {
            let point = handle.x < 0 ? tail : tip
            return viewRect(CGRect(origin: point, size: .zero)).origin
        }
        return handle.point(in: frame)
    }

    private func nearestHandle(to point: CGPoint, of item: Annotation) -> ResizeHandle? {
        let frame = selectionFrame(for: item)
        guard !frame.isEmpty else { return nil }
        var closest: ResizeHandle?
        var radius: CGFloat = 7
        for handle in handles(for: item, in: frame) {
            let p = handlePoint(handle, for: item, in: frame)
            let distance = hypot(p.x - point.x, p.y - point.y)
            if distance <= radius {
                closest = handle
                radius = distance
            }
        }
        return closest
    }

    override func resetCursorRects() {
        let cursor: NSCursor = tool == .selection ? .arrow : (tool == .text ? .iBeam : .crosshair)
        addCursorRect(imageFrame, cursor: cursor)
        if tool == .selection, selectedIndices.count > 1 {
            for index in selectedIndices { addCursorRect(selectionFrame(for: document.annotations[index]), cursor: .openHand) }
            return
        }
        guard field == nil, let item = selectionItem else { return }
        let box = selectionFrame(for: item)
        if tool == .selection, item.tool != .arrow { addCursorRect(box, cursor: .openHand) }
        for handle in handles(for: item, in: box) {
            let p = handlePoint(handle, for: item, in: box)
            let cursor: NSCursor = item.tool == .arrow ? .crosshair :
                (handle.x == 0 ? .resizeUpDown : (handle.y == 0 ? .resizeLeftRight : .crosshair))
            addCursorRect(CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10), cursor: cursor)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        AppPalette.workspace.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext, scale > 0 else { return }
        let frame = imageFrame
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 7, color: NSColor.black.withAlphaComponent(0.18).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(frame)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.clip(to: frame)
        ctx.translateBy(x: frame.minX, y: frame.minY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -visibleBounds.minX, y: -visibleBounds.minY)
        ctx.interpolationQuality = .high
        if let index = selectedIndex, let preview {
            document.draw(in: ctx, replacing: index, with: preview)
        } else {
            document.draw(in: ctx, replacing: editingIndex, with: draft, movement: movement)
        }
        ctx.restoreGState()
        if let cropSelection { cropSelection.draw(in: ctx, image: frame, frame: viewRect(cropSelection.rect)) }
        else if selectedIndices.count > 1 {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            let moved = Dictionary(uniqueKeysWithValues: movement.compactMap { change in change.after.map { (change.index, $0) } })
            for index in selectedIndices {
                let item = moved[index] ?? document.annotations[index]
                let box = selectionFrame(for: item)
                if !box.isEmpty { ctx.stroke(box) }
            }
        } else if field == nil, let item = selectionItem { drawSelection(item, in: ctx) }
        if let marquee {
            let frame = viewRect(marquee)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.13).cgColor)
            ctx.fill(frame)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(frame)
        }
    }

    private func drawSelection(_ item: Annotation, in ctx: CGContext) {
        let box = selectionFrame(for: item)
        guard !box.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if item.tool != .arrow {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(box)
        }
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1)
        if item.tool != .arrow { ctx.stroke(box) }
        ctx.setFillColor(NSColor.white.cgColor)
        for handle in handles(for: item, in: box) {
            let p = handlePoint(handle, for: item, in: box)
            let square = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
            ctx.fill(square)
            ctx.stroke(square)
        }
    }

    private func imagePoint(_ point: CGPoint, clipped: Bool = true) -> CGPoint {
        let area = visibleBounds
        let p = CGPoint(x: (point.x - imageFrame.minX) / scale + area.minX, y: (point.y - imageFrame.minY) / scale + area.minY)
        guard clipped else { return p }
        return CGPoint(x: min(max(area.minX, p.x), area.maxX), y: min(max(area.minY, p.y), area.maxY))
    }

    private func hitAnnotation(at point: CGPoint) -> Int? {
        let indexes = document.annotations.indices.reversed()
        let tolerance = 4 / scale
        // Ink is painted above blur regions. Hollow outlines only catch clicks inside on the second pass.
        return indexes.first {
            let item = document.annotations[$0]
            return item.tool != .blur && item.hit(point, tolerance: tolerance, outlineOnly: true)
        } ?? indexes.first { document.annotations[$0].hit(point, tolerance: tolerance, outlineOnly: false) }
    }

    override func mouseDown(with event: NSEvent) {
        finishText()
        guard scale > 0 else { return }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        let point = imagePoint(local, clipped: false)
        if tool == .crop {
            guard imageFrame.insetBy(dx: -7, dy: -7).contains(local) else { return }
            let cropPoint = imagePoint(local)
            let radius = 8 / scale
            cropSelection?.begin(at: cropPoint, radius: radius, in: document.bounds)
            return
        }
        let extend = event.modifierFlags.contains(.shift)
        if !extend, tool != .step, let index = selectedIndex, let item = selectedAnnotation, let handle = nearestHandle(to: local, of: item) {
            drag = .resizing(index: index, original: item, start: point, handle: handle)
            return
        }
        guard imageFrame.contains(local) else {
            if !extend { selectedIndices.removeAll() }
            if tool == .selection { drag = .marquee(start: imagePoint(local), base: selectedIndices) }
            selectionChanged()
            return
        }
        switch tool {
        case .crop: break
        case .selection:
            if let hit = hitAnnotation(at: point) {
                if extend {
                    if selectedIndices.contains(hit) { selectedIndices.remove(hit) } else { selectedIndices.insert(hit) }
                } else if event.clickCount == 2, document.annotations[hit].textFormat != nil {
                    selectedIndex = hit
                    beginText(at: point, editing: hit)
                } else {
                    if !selectedIndices.contains(hit) { selectedIndex = hit }
                    drag = .moving(start: point, hit: hit)
                }
            } else {
                if !extend { selectedIndices.removeAll() }
                drag = .marquee(start: point, base: selectedIndices)
            }
        case .text:
            selectedIndex = nil
            beginText(at: point)
        case .rectangle, .oval, .arrow, .blur, .highlighter, .step:
            selectedIndex = nil
            drag = .drawing(point)
            if tool == .highlighter { markerPoints = [point] }
        }
        selectionChanged()
    }

    override func mouseDragged(with event: NSEvent) {
        guard scale > 0 else { return }
        let local = convert(event.locationInWindow, from: nil)
        if tool == .crop {
            let point = imagePoint(local)
            cropSelection?.update(to: point, in: document.bounds)
            selectionChanged()
            return
        }
        guard let drag else { return }
        switch drag {
        case let .drawing(start):
            let point = imagePoint(local)
            if tool == .highlighter, let last = markerPoints.last {
                if hypot(point.x - last.x, point.y - last.y) * scale >= 1.5 { markerPoints.append(point) }
            } else {
                preview = drawing(from: start, to: point)
            }
        case let .resizing(_, original, start, handle):
            let point = imagePoint(local, clipped: false)
            let dx = point.x - start.x, dy = point.y - start.y
            preview = hypot(dx, dy) * scale < 1.5 ? nil : original.resized(handle, dx: dx, dy: dy, in: visibleBounds)
        case let .moving(start, _):
            let point = imagePoint(local, clipped: false)
            let dx = point.x - start.x, dy = point.y - start.y
            movement = hypot(dx, dy) * scale < 1.5 ? [] : document.movement(of: selectedIndices, dx: dx, dy: dy, in: visibleBounds)
        case let .marquee(start, base):
            let rect = CGRect(between: start, and: imagePoint(local))
            marquee = rect
            let hits = document.annotations.indices.filter { !rect.isEmpty && rect.intersects(document.annotations[$0].bounds) }
            selectedIndices = base.union(IndexSet(hits))
            selectionChanged()
        }
        needsDisplay = true
    }

    private func drawing(from start: CGPoint, to end: CGPoint) -> Annotation? {
        switch tool {
        case .arrow:
            guard hypot(end.x - start.x, end.y - start.y) * scale >= 4 else { return nil }
            return .arrow(start, end, ink.cgColor, nextValue(for: .arrow))
        case .rectangle, .oval, .blur:
            let rect = CGRect(between: start, and: end)
            let side = min(rect.width, rect.height)
            guard side * scale >= 2 else { return nil }
            if tool == .blur { return .blur(rect, radius: nextValue(for: .blur)) }
            return .outline(tool, rect, ink.cgColor, min(nextValue(for: tool), side / 3))
        case .step:
            return Annotation.step(end, ink.cgColor, nextValue(for: .step), numberColor: preferredNumberColor?.cgColor)
                .keptInside(visibleBounds)
        case .selection, .text, .highlighter, .crop: return nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        if tool == .crop {
            mouseDragged(with: event)
            cropSelection?.end()
            return
        }
        guard let drag else { return }
        mouseDragged(with: event)
        let result = draft
        let changes = movement
        discardDrag()
        switch drag {
        case .drawing:
            if let result {
                document.append(result)
                selectedIndex = document.annotations.count - 1
            } else if let index = hitAnnotation(at: imagePoint(convert(event.locationInWindow, from: nil))) {
                tool = .selection
                selectedIndex = index
            }
        case let .resizing(index, _, _, _):
            if let result { document.replace(at: index, with: result) }
        case let .moving(_, hit):
            if changes.isEmpty { selectedIndex = hit }
            else { document.commitMovement(changes) }
        case .marquee: break
        }
        selectionChanged()
    }

    override func keyDown(with event: NSEvent) {
        if tool == .crop {
            switch event.keyCode {
            case 36, 76: finishCrop(apply: true)
            case 53: finishCrop(apply: false)
            default: super.keyDown(with: event)
            }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { deleteSelection(); return }
        if event.keyCode == 53 { cancelOperation(nil); return }
        if tool == .selection || tool == .step,
           field == nil, drag == nil, let stepIndex = selectedIndex, let step = selectedAnnotation, step.tool == .step,
           event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
           event.specialKey == nil, let characters = event.characters,
           characters.rangeOfCharacter(from: .controlCharacters) == nil {
            let box = step.bounds
            let gap = 6 / scale
            let leftEdge = max(visibleBounds.minX, box.minX - gap)
            let rightStart = box.maxX + gap
            let onLeft = visibleBounds.maxX - rightStart < min(110 / scale, leftEdge - visibleBounds.minX)
            let font = nextFormat.font()
            let top = min(visibleBounds.maxY, box.midY + (font.ascender - font.descender) / 2)
            if tool == .selection { tool = .text }
            selectedIndex = nil
            if let existing = document.link(at: stepIndex)?.caption {
                beginText(at: box.origin, editing: existing)
                if let editor = field?.currentEditor() as? NSTextView {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
            } else {
                beginText(at: CGPoint(x: onLeft ? visibleBounds.minX : rightStart, y: top), rightEdge: onLeft ? leftEdge : nil)
                captionStep = stepIndex
            }
            selectionChanged()
            // Let the field editor handle the first keystroke, including accents and input methods.
            if let editor = field?.currentEditor() as? NSTextView { editor.keyDown(with: event) }
            else { field?.stringValue = characters }
            return
        }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "v" { select(.selection); return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if tool == .crop { finishCrop(apply: false); return }
        if case let .marquee(_, base) = drag { selectedIndices = base; discardDrag() }
        else if drag != nil { discardDrag() }
        else if field != nil { finishText(commit: false) }
        else { selectedIndex = nil }
        selectionChanged()
    }

    private func discardDrag() {
        drag = nil
        preview = nil
        marquee = nil
        movement = []
        markerPoints.removeAll()
        needsDisplay = true
    }

    private func beginText(at point: CGPoint, editing index: Int? = nil, rightEdge: CGFloat? = nil) {
        let input = NSTextField()
        textRightEdge = rightEdge
        input.alignment = rightEdge == nil ? .left : .right
        editingIndex = index
        captionStep = nil
        if let index, case let .text(value, anchor, color, format) = document.annotations[index] {
            editingFormat = format
            editingColor = NSColor(cgColor: color) ?? ink
            textOrigin = anchor
            input.stringValue = value
        } else {
            editingFormat = nextFormat
            editingColor = ink
            let font = editingFormat.font()
            textOrigin = CGPoint(x: min(point.x, max(visibleBounds.minX, visibleBounds.maxX - editingFormat.size)),
                                 y: max(point.y, min(visibleBounds.maxY, visibleBounds.minY + font.ascender - font.descender)))
        }
        input.drawsBackground = true
        input.isBezeled = false
        input.isBordered = false
        input.focusRingType = .default
        input.placeholderString = "Votre texte"
        input.setAccessibilityLabel("Texte de l’annotation")
        input.delegate = self
        input.cell?.usesSingleLineMode = true
        input.cell?.isScrollable = true
        field = input
        addSubview(input)
        positionField()
        window?.makeFirstResponder(input)
        styleField()
    }

    override func layout() {
        super.layout()
        positionField()
    }

    private func positionField() {
        guard let field, scale > 0 else { return }
        let font = editingFormat.font(at: scale)
        if field.font != font { field.font = font }
        let left = imageFrame.minX + (textOrigin.x - visibleBounds.minX) * scale
        let right = textRightEdge.map { imageFrame.minX + ($0 - visibleBounds.minX) * scale } ?? imageFrame.maxX
        let top = imageFrame.minY + (textOrigin.y - visibleBounds.minY) * scale
        let height = ceil(font.ascender - font.descender + 5)
        field.frame = CGRect(x: left - 2, y: top - height + 2,
                             width: max(28, right - left + 2), height: height)
    }

    private func styleField() {
        guard let field else { return }
        let font = editingFormat.font(at: scale)
        field.font = font
        field.textColor = editingColor
        let rgb = editingColor.usingColorSpace(.sRGB) ?? .black
        let luminance = 0.21 * rgb.redComponent + 0.72 * rgb.greenComponent + 0.07 * rgb.blueComponent
        field.backgroundColor = luminance > 0.55 ? .black : .white
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: editingColor,
            .underlineStyle: editingFormat.underline ? NSUnderlineStyle.single.rawValue : 0,
            .strikethroughStyle: editingFormat.strikethrough ? NSUnderlineStyle.single.rawValue : 0
        ]
        if let editor = field.currentEditor() as? NSTextView {
            editor.typingAttributes = attributes
            if let storage = editor.textStorage, !editor.hasMarkedText() {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
        } else {
            field.attributedStringValue = NSAttributedString(string: field.stringValue, attributes: attributes)
        }
    }

    func finishText(commit: Bool = true) {
        guard let input = field else { return }
        let value = input.currentEditor()?.string ?? input.stringValue
        let index = editingIndex
        let step = captionStep
        captionStep = nil
        field = nil
        editingIndex = nil
        input.delegate = nil
        input.removeFromSuperview()
        if commit {
            let empty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if empty, let index { document.remove(at: index); selectedIndex = nil }
            if !empty {
                var item = Annotation.text(value, textOrigin, editingColor.cgColor, editingFormat)
                if let textRightEdge { item = item.offset(dx: textRightEdge - item.bounds.maxX, dy: 0) }
                if let index {
                    if document.annotations.indices.contains(index), document.annotations[index] != item {
                        document.replace(at: index, with: item.keptInside(visibleBounds))
                    }
                } else {
                    document.append(item.keptInside(visibleBounds), captionFor: step)
                    selectedIndex = document.annotations.count - 1
                }
            }
        }
        selectionChanged()
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            finishText(commit: selector == #selector(NSResponder.insertNewline(_:)))
            window?.makeFirstResponder(self)
            return true
        default: return false
        }
    }
}
