import AppKit

final class AnnotationCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
        case drawing(CGPoint)
        case transforming(index: Int, original: Annotation, start: CGPoint, handle: ResizeHandle?)
    }

    private(set) var document: ImageDocument
    private(set) var tool: DrawingTool
    private(set) var selectedIndex: Int?
    var onSelectionChange: (() -> Void)?
    private var ink = NSColor(srgbRed: 0.84, green: 0.25, blue: 0.16, alpha: 1)
    private var markerInk = NSColor(srgbRed: 1, green: 0.83, blue: 0.08, alpha: 1)
    private var preferredText: TextFormat?
    private var drag: Drag?
    private var preview: Annotation?
    private var markerPoints: [CGPoint] = []
    private var field: NSTextField?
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
        document = next
        tool = next.annotations.isEmpty ? .rectangle : .selection
        selectionChanged()
    }

    var isDraggingAnnotation: Bool { drag != nil }

    var imageFrame: CGRect {
        let area = bounds.insetBy(dx: 20, dy: 20)
        guard area.width > 0, area.height > 0 else { return .zero }
        let size = document.bounds.size
        let ratio = min(2, area.width / size.width, area.height / size.height)
        let width = size.width * ratio
        let height = size.height * ratio
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    private var scale: CGFloat { imageFrame.width / document.bounds.width }
    var selectedAnnotation: Annotation? {
        guard let selectedIndex, document.annotations.indices.contains(selectedIndex) else { return nil }
        return document.annotations[selectedIndex]
    }
    private var nextFormat: TextFormat {
        preferredText ?? TextFormat(size: max(1, min((20 / (scale > 0 ? scale : 1)).rounded(), document.bounds.height * 0.75)))
    }
    var currentFormat: TextFormat { field != nil ? editingFormat : selectedAnnotation?.textFormat ?? nextFormat }
    var canFormatText: Bool { field != nil || tool == .text || selectedAnnotation?.textFormat != nil }
    private var activeTool: DrawingTool { selectedAnnotation?.tool ?? tool }
    var canChangeColor: Bool { field != nil || activeTool != .blur }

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
        guard let index = selectedIndex else { return }
        switch (edit.before, edit.after) {
        case (nil, _?) where edit.index <= index: selectedIndex = index + 1
        case (_?, nil) where edit.index == index: selectedIndex = nil
        case (_?, nil) where edit.index < index: selectedIndex = index - 1
        default: break
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func select(_ newTool: DrawingTool) {
        finishText()
        discardDrag()
        tool = newTool
        if newTool != .selection { selectedIndex = nil }
        selectionChanged()
    }

    func changeFormat(_ format: TextFormat) {
        guard format.size.isFinite, format.size > 0 else { return }
        preferredText = format
        if field != nil {
            editingFormat = format
            positionField()
            styleField()
        } else if let index = selectedIndex, case let .text(value, point, color, old)? = selectedAnnotation, old != format {
            document.replace(at: index, with: Annotation.text(value, point, color, format).keptInside(document.bounds))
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
        guard let index = selectedIndex else { return }
        finishText(commit: false)
        discardDrag()
        selectedIndex = nil
        document.remove(at: index)
        selectionChanged()
    }

    private var selectionItem: Annotation? {
        if case .transforming = drag, let preview { return preview }
        return selectedAnnotation
    }

    private var draft: Annotation? {
        guard markerPoints.count >= 2, scale > 0 else { return preview }
        return .highlighter(markerPoints, markerInk.cgColor, 18 / scale)
    }

    private func selectionFrame(for item: Annotation) -> CGRect {
        let box = item.bounds.intersection(document.bounds)
        guard !box.isNull, !box.isEmpty else { return .zero }
        return CGRect(x: imageFrame.minX + box.minX * scale, y: imageFrame.minY + box.minY * scale,
                      width: box.width * scale, height: box.height * scale)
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
            return CGPoint(x: imageFrame.minX + point.x * scale, y: imageFrame.minY + point.y * scale)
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
        ctx.interpolationQuality = .high
        if case let .transforming(index, _, _, _) = drag, let preview {
            document.draw(in: ctx, replacing: index, with: preview)
        } else {
            document.draw(in: ctx, replacing: editingIndex, with: draft)
        }
        ctx.restoreGState()
        if field == nil, let item = selectionItem { drawSelection(item, in: ctx) }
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
        let p = CGPoint(x: (point.x - imageFrame.minX) / scale, y: (point.y - imageFrame.minY) / scale)
        guard clipped else { return p }
        return CGPoint(x: min(max(0, p.x), document.bounds.width), y: min(max(0, p.y), document.bounds.height))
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
        if tool != .step, let index = selectedIndex, let item = selectedAnnotation, let handle = nearestHandle(to: local, of: item) {
            drag = .transforming(index: index, original: item, start: point, handle: handle)
            return
        }
        guard imageFrame.contains(local) else { selectedIndex = nil; selectionChanged(); return }
        switch tool {
        case .selection:
            selectedIndex = hitAnnotation(at: point)
            if let index = selectedIndex, let item = selectedAnnotation {
                if event.clickCount == 2, item.textFormat != nil { beginText(at: point, editing: index) }
                else { drag = .transforming(index: index, original: item, start: point, handle: nil) }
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
        guard let drag, scale > 0 else { return }
        let local = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .drawing(start):
            let point = imagePoint(local)
            if tool == .highlighter, let last = markerPoints.last {
                if hypot(point.x - last.x, point.y - last.y) * scale >= 1.5 { markerPoints.append(point) }
            } else {
                preview = drawing(from: start, to: point)
            }
        case let .transforming(_, original, start, handle):
            let point = imagePoint(local, clipped: false)
            let dx = point.x - start.x, dy = point.y - start.y
            if hypot(dx, dy) * scale < 1.5 { preview = nil }
            else if let handle { preview = original.resized(handle, dx: dx, dy: dy, in: document.bounds) }
            else { preview = original.offset(dx: dx, dy: dy).keptInside(document.bounds) }
        }
        needsDisplay = true
    }

    private func drawing(from start: CGPoint, to end: CGPoint) -> Annotation? {
        switch tool {
        case .arrow:
            guard hypot(end.x - start.x, end.y - start.y) * scale >= 4 else { return nil }
            return .arrow(start, end, ink.cgColor, 3.5 / scale)
        case .rectangle, .oval, .blur:
            let rect = CGRect(between: start, and: end)
            let side = min(rect.width, rect.height)
            guard side * scale >= 2 else { return nil }
            if tool == .blur { return .blur(rect) }
            return .outline(tool, rect, ink.cgColor, min(3 / scale, side / 3))
        case .step:
            let diameter = min(30 / scale, document.bounds.width, document.bounds.height)
            return Annotation.step(end, ink.cgColor, diameter).keptInside(document.bounds)
        case .selection, .text, .highlighter: return nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        mouseDragged(with: event)
        let result = draft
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
        case let .transforming(index, _, _, _):
            if let result { document.replace(at: index, with: result) }
        }
        selectionChanged()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { deleteSelection(); return }
        if event.keyCode == 53 { cancelOperation(nil); return }
        if tool == .selection || tool == .step,
           field == nil, drag == nil, let step = selectedAnnotation, step.tool == .step,
           event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
           event.specialKey == nil, let characters = event.characters,
           characters.rangeOfCharacter(from: .controlCharacters) == nil {
            let box = step.bounds
            let gap = 6 / scale
            let leftEdge = max(0, box.minX - gap)
            let rightStart = box.maxX + gap
            let onLeft = document.bounds.width - rightStart < min(110 / scale, leftEdge)
            let font = nextFormat.font()
            let top = min(document.bounds.height, box.midY + (font.ascender - font.descender) / 2)
            if tool == .selection { tool = .text }
            selectedIndex = nil
            beginText(at: CGPoint(x: onLeft ? 0 : rightStart, y: top), rightEdge: onLeft ? leftEdge : nil)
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
        if drag != nil { discardDrag() }
        else if field != nil { finishText(commit: false) }
        else { selectedIndex = nil }
        selectionChanged()
    }

    private func discardDrag() {
        drag = nil
        preview = nil
        markerPoints.removeAll()
        needsDisplay = true
    }

    private func beginText(at point: CGPoint, editing index: Int? = nil, rightEdge: CGFloat? = nil) {
        let input = NSTextField()
        textRightEdge = rightEdge
        input.alignment = rightEdge == nil ? .left : .right
        editingIndex = index
        if let index, case let .text(value, anchor, color, format) = document.annotations[index] {
            editingFormat = format
            editingColor = NSColor(cgColor: color) ?? ink
            textOrigin = anchor
            input.stringValue = value
        } else {
            editingFormat = nextFormat
            editingColor = ink
            let font = editingFormat.font()
            textOrigin = CGPoint(x: min(point.x, max(0, document.bounds.width - editingFormat.size)),
                                 y: max(point.y, min(document.bounds.height, font.ascender - font.descender)))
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
        let left = imageFrame.minX + textOrigin.x * scale
        let right = textRightEdge.map { imageFrame.minX + $0 * scale } ?? imageFrame.maxX
        let top = imageFrame.minY + textOrigin.y * scale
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
                        document.replace(at: index, with: item.keptInside(document.bounds))
                    }
                } else {
                    document.append(item.keptInside(document.bounds))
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
