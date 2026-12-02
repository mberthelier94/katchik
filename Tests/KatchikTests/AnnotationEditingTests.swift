import AppKit
import CoreText
import XCTest
@testable import Katchik

@MainActor private struct CanvasDriver {
    let editor: Editor
    var canvas: AnnotationCanvas { editor.canvas }

    func mouse(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        let window = editor.window!
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = canvas.imageFrame
        let viewport = canvas.tool == .crop ? canvas.document.bounds : canvas.document.cropRect
        let scale = frame.width / viewport.width
        let local = CGPoint(x: frame.minX + (p.x - viewport.minX) * scale, y: frame.minY + (p.y - viewport.minY) * scale)
        let event = NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil), modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: clicks, pressure: 1)!
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    func click(_ p: CGPoint, count: Int = 1) {
        mouse(.leftMouseDown, p, clicks: count)
        mouse(.leftMouseUp, p, clicks: count)
    }

    func drag(from start: CGPoint, through points: [CGPoint] = [], to end: CGPoint) {
        mouse(.leftMouseDown, start)
        for point in points { mouse(.leftMouseDragged, point) }
        mouse(.leftMouseUp, end)
    }

    func press(_ characters: String, keyCode: UInt16) {
        let window = editor.window!
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        window.sendEvent(event)
    }
}

final class AnnotationEditingTests: XCTestCase {
    private let red = CGColor(srgbRed: 0.9, green: 0, blue: 0, alpha: 1)

    @MainActor private func textInspector(in root: NSView) throws -> TextInspector {
        let options = root.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
        return try XCTUnwrap(options.compactMap { $0 as? TextInspector }.first)
    }

    @MainActor private func toolbarButtons(in view: NSView) -> [ToolbarButton] {
        view.subviews.compactMap { $0 as? ToolbarButton } + view.subviews.flatMap { toolbarButtons(in: $0) }
    }

    @MainActor private func visibleViews(in root: NSView) -> [NSView] {
        root.isHidden ? [] : [root] + root.subviews.flatMap { visibleViews(in: $0) }
    }

    @MainActor private func adjust(_ label: String, to value: CGFloat, in root: NSView) throws {
        let slider = try XCTUnwrap(visibleViews(in: root).compactMap { $0 as? NSSlider }.first { $0.accessibilityLabel() == label })
        slider.doubleValue = value
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
    }

    @MainActor func testTypingAfterAStepCreatesAnEditableCaptionBesideIt() throws {
        _ = NSApplication.shared
        let editor = Editor(image: try image())
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor)
        let canvas = driver.canvas
        canvas.select(.step)
        driver.click(CGPoint(x: 120, y: 200))
        XCTAssertEqual(canvas.document.annotations.map(\.tool), [.step])
        XCTAssertTrue(canvas.subviews.compactMap { $0 as? NSTextField }.isEmpty)
        driver.press("v", keyCode: 9)
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(field.currentEditor()?.string ?? field.stringValue, "v")
        if let text = field.currentEditor() { text.string = "vérifier" } else { field.stringValue = "vérifier" }
        canvas.finishText()
        XCTAssertEqual(canvas.document.annotations.map(\.tool), [.step, .text])
        let first = canvas.document.annotations[0].bounds
        guard case let .text(value, _, _, _) = canvas.document.annotations[1] else { return XCTFail("Légende attendue") }
        XCTAssertEqual(value, "vérifier")
        XCTAssertGreaterThan(canvas.document.annotations[1].bounds.minX, first.maxX)
        XCTAssertEqual(canvas.tool, .step)

        driver.click(CGPoint(x: 630, y: 210))
        driver.press("é", keyCode: 19)
        let edgeField = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(edgeField.currentEditor()?.string ?? edgeField.stringValue, "é")
        XCTAssertEqual(edgeField.alignment, .right)
        canvas.finishText()
        XCTAssertLessThan(canvas.document.annotations[3].bounds.maxX, canvas.document.annotations[2].bounds.minX)
        driver.click(CGPoint(x: 180, y: 80))
        driver.press("a", keyCode: 0)
        canvas.cancelOperation(nil)
        XCTAssertEqual(canvas.document.annotations.map(\.tool), [.step, .text, .step, .text, .step])
    }

    @MainActor func testTypingOnASelectedStepSwitchesToTextAndCaptionsThatStep() throws {
        _ = NSApplication.shared
        let first = Annotation.step(CGPoint(x: 120, y: 300), red, 30)
        let target = CGPoint(x: 620, y: 100)
        let second = Annotation.step(target, red, 36)
        let document = ImageDocument(try image(), annotations: [first, second])
        let editor = Editor(document: document, recent: nil, pasteboard: .general, downloads: { .temporaryDirectory })
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor)
        let root = try XCTUnwrap(editor.window?.contentView)
        let inspector = try textInspector(in: root)
        let buttons = toolbarButtons(in: root)
        let selectButton = try XCTUnwrap(buttons.first { $0.title == DrawingTool.selection.title })
        let textButton = try XCTUnwrap(buttons.first { $0.title == DrawingTool.text.title })

        selectButton.performClick(nil)
        driver.click(target)
        root.layoutSubtreeIfNeeded()
        let initialFrame = driver.canvas.imageFrame
        let initialCanvas = driver.canvas.frame
        XCTAssertEqual(driver.canvas.selectedIndex, 1)
        XCTAssertTrue(inspector.isHidden)
        driver.press("v", keyCode: 9)
        XCTAssertEqual(driver.canvas.tool, .text)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(driver.canvas.imageFrame, initialFrame)
        XCTAssertEqual(driver.canvas.frame, initialCanvas)
        XCTAssertEqual(textButton.state, .on)
        XCTAssertEqual(selectButton.state, .off)
        XCTAssertFalse(inspector.isHidden)
        let field = try XCTUnwrap(driver.canvas.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertTrue(editor.window?.firstResponder === field.currentEditor())
        XCTAssertEqual(field.currentEditor()?.string, "v")
        driver.press("u", keyCode: 32)
        driver.press("\r", keyCode: 36)

        XCTAssertEqual(document.annotations.count, 3)
        let caption = try XCTUnwrap(document.annotations.last)
        guard case let .text(value, _, _, _) = caption else { return XCTFail("Légende attendue") }
        XCTAssertEqual(value, "vu")
        XCTAssertLessThan(caption.bounds.maxX, second.bounds.minX)
        XCTAssertEqual(caption.bounds.midY, target.y, accuracy: 1)
        XCTAssertEqual(driver.canvas.tool, .text)
        editor.undo(nil)
        XCTAssertEqual(document.annotations, [first, second])
    }

    private func image() throws -> CGImage {
        let ctx = try imageContext(width: 640, height: 420, colorSpace: nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 420))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func crop(_ image: CGImage, at rect: CGRect) throws -> CGImage {
        let box = rect.integral
        return try XCTUnwrap(image.cropping(to: CGRect(x: box.minX, y: CGFloat(image.height) - box.maxY,
                                                      width: box.width, height: box.height)))
    }

    @MainActor func testSelectionResizeDeleteAndUndoPreserveOrder() async throws {
        _ = NSApplication.shared
        let rect = Annotation.outline(.rectangle, CGRect(x: 20, y: 30, width: 130, height: 80), red, 4)
        let oval = Annotation.outline(.oval, CGRect(x: 220, y: 90, width: 90, height: 70), red, 4)
        let doc = ImageDocument(try image(), annotations: [rect, oval])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = Editor(document: doc, recent: nil, pasteboard: board, downloads: { FileManager.default.temporaryDirectory })
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor)
        driver.click(.init(x: 60, y: 55))
        XCTAssertEqual(driver.canvas.selectedIndex, 0)
        let clean = try ImageOutput.encoded(doc.rendered())
        editor.copy(nil)
        XCTAssertEqual(board.data(forType: .png), clean)
        driver.mouse(.leftMouseDown, .init(x: 150, y: 70))
        for x in [160, 170, 190] { driver.mouse(.leftMouseDragged, .init(x: x, y: 70)) }
        XCTAssertEqual(doc.annotations[0], rect)
        driver.mouse(.leftMouseUp, .init(x: 190, y: 70))
        XCTAssertEqual(doc.undoStack.count, 3)
        XCTAssertEqual(doc.annotations[0].bounds.width, 170, accuracy: 0.001)
        XCTAssertEqual(doc.annotations[0].bounds.height, 80, accuracy: 0.001)
        let resized = doc.annotations[0]
        let backspace = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: editor.window!.windowNumber, context: nil, characters: "\u{7f}",
                                         charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        driver.canvas.keyDown(with: backspace)
        XCTAssertEqual(doc.annotations, [oval])
        editor.undo(nil)
        XCTAssertEqual(doc.annotations, [resized, oval])
        editor.undo(nil)
        XCTAssertEqual(doc.annotations, [rect, oval])
        editor.redo(nil)
        XCTAssertEqual(doc.annotations, [resized, oval])

        driver.click(.init(x: 260, y: 120))
        XCTAssertEqual(driver.canvas.selectedIndex, 1)
        driver.mouse(.leftMouseDown, .init(x: 220, y: 160))
        driver.mouse(.leftMouseDragged, .init(x: 200, y: 190))
        driver.canvas.cancelOperation(nil)
        driver.mouse(.leftMouseUp, .init(x: 200, y: 190))
        XCTAssertEqual(doc.annotations[1], oval)
        driver.mouse(.leftMouseDown, .init(x: 220, y: 160))
        driver.mouse(.leftMouseUp, .init(x: 200, y: 190))
        XCTAssertEqual(doc.annotations[1].bounds.minX, 200, accuracy: 0.001)
        XCTAssertEqual(doc.annotations[1].bounds.maxY, 190, accuracy: 0.001)
        XCTAssertEqual(doc.annotations[1].bounds.maxX, 310, accuracy: 0.001)
        XCTAssertEqual(doc.annotations[1].bounds.minY, 90, accuracy: 0.001)
    }

    @MainActor func testTextInspectorFormattingDecorationsResizingAndEditing() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = Editor(image: try image(), pasteboard: board)
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor)
        let doc = driver.canvas.document
        driver.canvas.select(.text)
        driver.click(.init(x: 75, y: 280))
        func enterText(_ text: String) throws {
            let field = try XCTUnwrap(driver.canvas.subviews.compactMap { $0 as? NSTextField }.first)
            if let editor = field.currentEditor() { editor.string = text } else { field.stringValue = text }
            driver.canvas.finishText()
        }
        try enterText("I      I")
        let inspector = try textInspector(in: XCTUnwrap(editor.window?.contentView))
        let popups = inspector.arrangedSubviews.compactMap { $0 as? NSPopUpButton }
        let family = try XCTUnwrap(popups.first { $0.toolTip == "Famille de police" })
        XCTAssertNotNil(family.item(withTitle: "Menlo"))
        family.selectItem(withTitle: "Menlo")
        _ = family.sendAction(family.action, to: family.target)
        let size = try XCTUnwrap(inspector.arrangedSubviews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
        size.stringValue = "36"
        inspector.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: size))
        let weight = try XCTUnwrap(popups.first { $0.toolTip == "Graisse de la police" })
        weight.selectItem(withTitle: "Moyen")
        _ = weight.sendAction(weight.action, to: weight.target)
        XCTAssertEqual(driver.canvas.currentFormat.weight, .medium)
        for name in ["Gras", "Italique", "Souligné", "Barré"] {
            let toggle = try XCTUnwrap(inspector.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.toolTip == name })
            toggle.performClick(nil)
        }
        let format = try XCTUnwrap(doc.annotations[0].textFormat)
        XCTAssertEqual(format, TextFormat(size: 36, family: "Menlo", weight: .bold, italic: true, underline: true, strikethrough: true))
        let font = format.font()
        XCTAssertEqual(font.familyName, "Menlo")
        XCTAssertTrue(CTFontGetSymbolicTraits(font).contains([.italicTrait, .boldTrait]))
        guard case let .text(value, anchor, color, _) = doc.annotations[0] else { return XCTFail("Texte attendu") }
        var plain = format
        plain.underline = false
        plain.strikethrough = false
        let plainDoc = ImageDocument(try image(), annotations: [.text(value, anchor, color, plain)])
        let decorated = try doc.rendered()
        let undecorated = try plainDoc.rendered()
        let x = Int(doc.annotations[0].bounds.midX)
        let base = anchor.y - font.ascender
        for y in [base + CTFontGetUnderlinePosition(font), base + font.xHeight * 0.48] {
            let sample = CGRect(x: x - 1, y: decorated.height - Int(y) - 3, width: 3, height: 6)
            let on = try XCTUnwrap(decorated.cropping(to: sample))
            let off = try XCTUnwrap(undecorated.cropping(to: sample))
            XCTAssertNotEqual(try ImageOutput.encoded(on), try ImageOutput.encoded(off))
        }
        editor.copy(nil)
        XCTAssertEqual(board.data(forType: .png), try ImageOutput.encoded(decorated))
        let old = doc.annotations[0].bounds
        driver.mouse(.leftMouseDown, .init(x: old.maxX, y: old.maxY))
        driver.mouse(.leftMouseUp, .init(x: old.maxX + old.width / 2, y: old.maxY + old.height / 2))
        XCTAssertEqual(try XCTUnwrap(doc.annotations[0].textFormat).size, 54, accuracy: 0.05)
        XCTAssertEqual(doc.annotations[0].bounds.minX, old.minX, accuracy: 0.01)
        XCTAssertEqual(doc.annotations[0].bounds.minY, old.minY, accuracy: 0.01)
        driver.canvas.select(.selection)
        let bounds = doc.annotations[0].bounds
        driver.click(.init(x: bounds.midX, y: bounds.midY), count: 2)
        try enterText("Corrigé")
        guard case let .text(newValue, _, _, newStyle) = doc.annotations[0] else { return XCTFail("Texte attendu") }
        XCTAssertEqual(newValue, "Corrigé")
        XCTAssertTrue(newStyle.strikethrough)
        XCTAssertEqual(doc.annotations.count, 1)
    }

    @MainActor func testSelectingTextKeepsCanvasStillAndCopyFeedbackClearsOnEdit() throws {
        _ = NSApplication.shared
        let text = Annotation.text("À corriger", CGPoint(x: 70, y: 300), red, TextFormat(size: 28))
        let doc = ImageDocument(try image(), annotations: [text])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = Editor(document: doc, recent: nil, pasteboard: board, downloads: { FileManager.default.temporaryDirectory })
        defer { editor.close() }
        let root = try XCTUnwrap(editor.window?.contentView)
        let inspector = try textInspector(in: root)
        let driver = CanvasDriver(editor: editor)
        let controls = toolbarButtons(in: root)
        let copy = try XCTUnwrap(controls.first { $0.title == "Copier" })
        let rectangle = try XCTUnwrap(controls.first { $0.title == "Rectangle" })
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(inspector.isHidden)
        let initialHeight = driver.canvas.frame.height
        let point = CGPoint(x: text.bounds.midX, y: text.bounds.midY)
        driver.mouse(.leftMouseDown, point)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(driver.canvas.frame.height, initialHeight)
        driver.mouse(.leftMouseUp, point)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(doc.annotations, [text])
        XCTAssertFalse(inspector.isHidden)
        XCTAssertEqual(driver.canvas.frame.height, initialHeight)
        rectangle.performClick(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(inspector.isHidden)
        XCTAssertEqual(driver.canvas.frame.height, initialHeight)
        XCTAssertEqual(driver.canvas.tool, .rectangle)
        copy.performClick(nil)
        XCTAssertEqual(copy.title, "Copié")
        XCTAssertEqual(board.data(forType: .png), try ImageOutput.encoded(doc.rendered()))
        doc.append(.outline(.oval, CGRect(x: 10, y: 25, width: 35, height: 44), red, 2))
        XCTAssertEqual(copy.title, "Copier")
    }

    @MainActor func testContextualOptionsFitTheFixedRowAndEditTheSelectedShape() throws {
        _ = NSApplication.shared
        let editor = Editor(image: try image())
        defer { editor.close() }
        let window = try XCTUnwrap(editor.window)
        let root = try XCTUnwrap(window.contentView)
        let canvas = editor.canvas
        let driver = CanvasDriver(editor: editor)
        let document = canvas.document
        let buttons = toolbarButtons(in: root)
        let undo = try XCTUnwrap(buttons.first { $0.toolTip == "Annuler (⌘Z)" })
        let redo = try XCTUnwrap(buttons.first { $0.toolTip == "Rétablir (⇧⌘Z)" })
        let options = try XCTUnwrap(root.subviews.first { $0.accessibilityLabel() == "Options de l’annotation" })
        for width in [680, 850, 909, 910, 1080, 1240] {
            window.setContentSize(NSSize(width: width, height: 560))
            root.layoutSubtreeIfNeeded()
            let frame = canvas.imageFrame
            for tool in DrawingTool.toolbarOrder {
                canvas.select(tool)
                root.layoutSubtreeIfNeeded()
                let controls = visibleViews(in: options).compactMap { $0 as? NSControl }
                XCTAssertTrue(controls.contains(undo) && controls.contains(redo))
                for control in controls {
                    let alignment = control.alignmentRect(forFrame: control.frame)
                    let rect = try XCTUnwrap(control.superview).convert(alignment, to: options)
                    XCTAssertTrue(options.bounds.insetBy(dx: -1, dy: -1).contains(rect), "\(tool) · \(control.accessibilityLabel() ?? (control as? NSTextField)?.stringValue ?? "") · \(rect) in \(options.bounds) · \(width)")
                }
                XCTAssertEqual(canvas.imageFrame, frame, "\(tool) à \(width) pt")
                if tool == .text {
                    let inspector = try textInspector(in: root)
                    XCTAssertFalse(inspector.isHiddenOrHasHiddenAncestor)
                    let right = inspector.convert(inspector.bounds, to: root).maxX
                    XCTAssertLessThan(right, undo.convert(undo.bounds, to: root).minX)
                }
            }
        }
        for (tool, width) in [(DrawingTool.rectangle, CGFloat(8)), (.oval, 14)] {
            canvas.select(tool)
            try adjust("Épaisseur du trait", to: width, in: root)
            driver.drag(from: .init(x: 70, y: 80), to: .init(x: 250, y: 240))
            XCTAssertEqual(canvas.selectedAnnotation?.adjustmentValue(in: document.bounds), width)
        }
        canvas.select(.selection)
        driver.click(.init(x: 160, y: 235))
        let count = document.undoStack.count
        let before = try ImageOutput.encoded(document.rendered())
        func displayedCanvas() throws -> Data {
            let bitmap = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let previousDisplay = try displayedCanvas()
        canvas.changeAdjustment(to: 18, commit: false)
        canvas.changeAdjustment(to: 20, commit: false)
        XCTAssertEqual(document.undoStack.count, count)
        XCTAssertEqual(try ImageOutput.encoded(document.rendered()), before)
        XCTAssertNotEqual(try displayedCanvas(), previousDisplay)
        try adjust("Épaisseur du trait", to: 22, in: root)
        XCTAssertEqual(document.undoStack.count, count + 1)
        XCTAssertEqual(canvas.selectedAnnotation?.adjustmentValue(in: document.bounds), 22)
        XCTAssertNotEqual(try ImageOutput.encoded(document.rendered()), before)
        undo.performClick(nil)
        XCTAssertEqual(canvas.adjustmentValue, 14)
        redo.performClick(nil)
        XCTAssertEqual(canvas.adjustmentValue, 22)
        canvas.select(.rectangle)
        XCTAssertEqual(canvas.adjustmentValue, 8)
    }

    @MainActor func testStepDiameterMovesItsCaptionAndNumberColorCanReturnToAuto() throws {
        _ = NSApplication.shared
        let document = ImageDocument(try image())
        let center = CGPoint(x: 150, y: 210)
        document.append(.step(center, red, 30))
        document.append(.text("Vérifier", CGPoint(x: 173, y: 220), red, 22), captionFor: 0)
        let editor = Editor(document: document, recent: nil, pasteboard: .general, downloads: { .temporaryDirectory })
        defer { editor.close() }
        let root = try XCTUnwrap(editor.window?.contentView)
        let driver = CanvasDriver(editor: editor)
        driver.click(center)
        let oldCaption = document.annotations[1]
        try adjust("Diamètre du cercle", to: 58, in: root)
        XCTAssertEqual(document.annotations[1].bounds.minX, oldCaption.bounds.minX + 14, accuracy: 0.01)
        editor.undo(nil)
        XCTAssertEqual(document.annotations[1], oldCaption)
        editor.redo(nil)
        let crop = document.annotations[0].bounds
        let automatic = try ImageOutput.encoded(self.crop(document.rendered(), at: crop))
        let controls = visibleViews(in: root)
        let well = try XCTUnwrap(controls.compactMap { $0 as? NSColorWell }.first { $0.accessibilityLabel() == "Couleur du numéro de l’étape" })
        let reset = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "Auto" })
        XCTAssertEqual(reset.state, .on)
        well.color = .green
        XCTAssertTrue(well.sendAction(well.action, to: well.target))
        XCTAssertEqual(reset.state, .off)
        XCTAssertNotEqual(try ImageOutput.encoded(self.crop(document.rendered(), at: crop)), automatic)
        reset.performClick(nil)
        XCTAssertNil(driver.canvas.stepNumberColor)
        XCTAssertEqual(reset.state, .on)
        XCTAssertEqual(try ImageOutput.encoded(self.crop(document.rendered(), at: crop)), automatic)
        editor.undo(nil)
        XCTAssertNotNil(driver.canvas.stepNumberColor)
    }

    @MainActor func testNewToolsFromToolbarThroughCopySaveAndRelaunch() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let historyFolder = folder.appendingPathComponent("Captures")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: historyFolder)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var presented: Editor?
        let app = AppDelegate(pasteboard: board, history: store, downloads: { folder },
                              present: { presented = $0 as? Editor })
        await app.acceptCapture(try image(), action: .annotate)
        let editor = try XCTUnwrap(presented)
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor)
        let doc = driver.canvas.document
        let root = try XCTUnwrap(editor.window?.contentView)
        let controls = toolbarButtons(in: root)
        func choose(_ tool: DrawingTool) throws {
            try XCTUnwrap(controls.first { $0.title == tool.title }).performClick(nil)
            XCTAssertEqual(driver.canvas.tool, tool)
        }

        try choose(.arrow)
        try adjust("Épaisseur du trait", to: 10, in: root)
        let tail = CGPoint(x: 170, y: 340), tip = CGPoint(x: 60, y: 340)
        driver.drag(from: tail, to: tip)
        try choose(.selection)
        driver.click(.init(x: 105, y: 340))
        XCTAssertEqual(driver.canvas.selectedIndex, 0)
        driver.drag(from: tip, to: .init(x: 80, y: 315))
        guard case let .arrow(savedTail, savedTip, _, thickness) = doc.annotations.first else {
            return XCTFail("Flèche attendue.")
        }
        XCTAssertEqual(savedTail.x, tail.x, accuracy: 0.01)
        XCTAssertEqual(savedTip.x, 80, accuracy: 0.01)
        XCTAssertEqual(savedTip.y, 315, accuracy: 0.01)
        XCTAssertEqual(thickness, 10)

        try choose(.highlighter)
        try adjust("Opacité", to: 62, in: root)
        driver.drag(from: .init(x: 260, y: 100), through: [.init(x: 305, y: 130)], to: .init(x: 350, y: 100))
        guard case let .highlighter(points, _, width, opacity) = doc.annotations[1] else { return XCTFail("Surligneur attendu.") }
        XCTAssertEqual(opacity, 0.62, accuracy: 0.001)
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points[1].y, 130, accuracy: 0.01)
        XCTAssertGreaterThan(width, 0)
        try choose(.blur)
        try adjust("Rayon du flou", to: 24, in: root)
        driver.drag(from: .init(x: 30, y: 90), to: .init(x: 150, y: 190))
        XCTAssertFalse(driver.canvas.canChangeColor)
        XCTAssertEqual(doc.annotations[2].adjustmentValue(in: doc.bounds), 24)
        try choose(.step)
        try adjust("Diamètre du cercle", to: 44, in: root)
        let number = try XCTUnwrap(visibleViews(in: root).compactMap { $0 as? NSColorWell }.first { $0.toolTip == "Couleur du numéro de l’étape" })
        number.color = .yellow
        XCTAssertTrue(number.sendAction(number.action, to: number.target))
        let stepPoints = [CGPoint(x: 390, y: 305), CGPoint(x: 460, y: 305), CGPoint(x: 530, y: 305)]
        for point in stepPoints { driver.click(point) }
        guard case let .step(_, _, diameter, ink) = doc.annotations[3] else { return XCTFail("Étape attendue") }
        XCTAssertEqual(diameter, 44)
        XCTAssertEqual(ink, NSColor.yellow.cgColor)
        let tools: [DrawingTool] = [.arrow, .highlighter, .blur, .step, .step, .step]
        XCTAssertEqual(doc.annotations.map(\.tool), tools)
        let output = try doc.rendered()
        let stamps = try doc.annotations.suffix(3).map { try ImageOutput.encoded(crop(output, at: $0.bounds)) }
        XCTAssertEqual(Set(stamps).count, 3)

        let lastStamp = try XCTUnwrap(doc.annotations.last?.bounds)
        try choose(.selection)
        driver.click(stepPoints[1])
        editor.deleteAnnotation(nil)
        XCTAssertEqual(doc.annotations.map(\.tool), Array(tools.dropLast()))
        XCTAssertNotEqual(try ImageOutput.encoded(crop(doc.rendered(), at: lastStamp)), stamps.last)
        editor.undo(nil)
        XCTAssertEqual(try ImageOutput.encoded(crop(doc.rendered(), at: lastStamp)), stamps.last)

        let png = try ImageOutput.encoded(doc.rendered())
        editor.copy(nil)
        editor.saveCapture(nil)
        XCTAssertEqual(board.data(forType: .png), png)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let saved = try XCTUnwrap(files.first { $0.pathExtension == "png" })
        XCTAssertEqual(try Data(contentsOf: saved), png)

        let reloaded = CaptureHistory(directory: historyFolder)
        try reloaded.load()
        let record = try XCTUnwrap(reloaded.entries.first)
        let restored = try reloaded.document(for: record)
        XCTAssertEqual(restored.annotations.map(\.tool), tools)
        XCTAssertEqual(restored.undoStack.count, doc.undoStack.count)
        XCTAssertEqual(restored.redoStack.count, doc.redoStack.count)
        let thumb = try await reloaded.thumbnail(for: record)
        XCTAssertEqual(thumb.width, 360)
    }

    func testBlurRegionsReplaceTransparentPixelsOnlyInsideTheirUnion() throws {
        let ctx = try imageContext(width: 192, height: 128, colorSpace: nil)
        ctx.setFillColor(red)
        for x in stride(from: 0, to: 192, by: 4) {
            ctx.fill(CGRect(x: x, y: 64, width: 2, height: 64))
        }
        let image = try XCTUnwrap(ctx.makeImage())
        let doc = ImageDocument(image, annotations: [
            .blur(CGRect(x: 16, y: 76, width: 90, height: 42)),
            .blur(CGRect(x: 66, y: 80, width: 76, height: 38))
        ])
        let rendered = try doc.rendered()
        func alpha(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
            let pixel = try crop(image, at: CGRect(x: x, y: y, width: 1, height: 1))
            let sample = try imageContext(width: 1, height: 1, colorSpace: nil)
            sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return try XCTUnwrap(sample.data).load(fromByteOffset: 3, as: UInt8.self)
        }
        for x in [40, 42, 84, 86, 124, 126] {
            let value = try alpha(rendered, x: x, y: 100)
            XCTAssertGreaterThan(value, 45)
            XCTAssertLessThan(value, 220)
        }
        XCTAssertEqual(try alpha(rendered, x: 8, y: 100), 255)
        XCTAssertEqual(try alpha(rendered, x: 10, y: 100), 0)
        XCTAssertEqual(try alpha(rendered, x: 84, y: 20), 0)

        let weak = Annotation.blur(CGRect(x: 16, y: 76, width: 90, height: 42), radius: 1)
        let strong = Annotation.blur(CGRect(x: 66, y: 80, width: 76, height: 38), radius: 22)
        let inside = CGRect(x: 70, y: 81, width: 30, height: 32)
        func pixels(_ layers: [Annotation], at rect: CGRect) throws -> Data {
            try ImageOutput.encoded(crop(ImageDocument(image, annotations: layers).rendered(), at: rect))
        }
        XCTAssertNotEqual(try pixels([weak], at: inside), try pixels([strong], at: inside))
        XCTAssertEqual(try pixels([strong, weak], at: inside), try pixels([strong], at: inside))
        XCTAssertEqual(try pixels([weak, strong], at: inside), try pixels([strong], at: inside))
        let left = CGRect(x: 20, y: 81, width: 40, height: 32)
        XCTAssertEqual(try pixels([weak, strong], at: left), try pixels([weak], at: left))
    }

    func testOlderEffectAnnotationsKeepTheirOriginalAppearance() throws {
        let color = #"{"red":1,"green":0,"blue":0,"alpha":1}"#
        let json = """
        [{"blur":{"_0":[[16,30],[54,40]]}},
         {"highlighter":{"_0":[[20,40],[90,44]],"_1":\(color),"_2":18}},
         {"step":{"_0":[100,75],"_1":\(color),"_2":36}}]
        """
        let layers = try JSONDecoder().decode([Annotation].self, from: Data(json.utf8))
        let doc = ImageDocument(try image(), annotations: layers)
        XCTAssertEqual(layers[0].adjustmentValue(in: doc.bounds), 10.5)
        XCTAssertEqual(layers[1].adjustmentValue(in: doc.bounds), 36)
        guard case let .step(_, _, _, numberColor) = layers[2] else { return XCTFail("Étape attendue") }
        XCTAssertNil(numberColor)
        let changed = layers.enumerated().map { $0.element.adjusted(to: [22, 75, 58][$0.offset], in: doc.bounds) }
        let restored = try JSONDecoder().decode([Annotation].self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(restored.compactMap { $0.adjustmentValue(in: doc.bounds) }, [22, 75, 58])
    }

    @MainActor func testLegacyLayersAndRedoSurviveNewOperationsAndRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureHistory(directory: folder)
        let original = try image()
        let record = CaptureRecord(image: original)
        try await store.archive(record, document: ImageDocument(original))
        let legacy = """
        {"annotations":[{"text":{"_0":"ancien","_1":[20,140],"_2":{"red":1,"green":0,"blue":0,"alpha":1},"_3":22}}],
         "undone":[{"outline":{"_0":2,"_1":[[60,30],[140,90]],"_2":{"red":0,"green":0,"blue":1,"alpha":1},"_3":3}},
                   {"outline":{"_0":1,"_1":[[90,75],[70,50]],"_2":{"red":0,"green":1,"blue":0,"alpha":1},"_3":4}}]}
        """
        try Data(legacy.utf8).write(to: folder.appendingPathComponent(record.id).appendingPathComponent("edits.json"))
        var doc = try store.document(for: record)
        XCTAssertEqual(doc.annotations[0].textFormat, TextFormat(size: 22, weight: .semibold))
        doc.redo()
        doc.redo()
        XCTAssertEqual(doc.annotations[1].bounds.width, 70)
        XCTAssertEqual(doc.annotations[2].bounds.width, 140)
        let styled = TextFormat(size: 31, family: "Menlo", weight: .medium, italic: true, underline: true, strikethrough: true)
        doc.replace(at: 0, with: .text("ancien", .init(x: 20, y: 140), red, styled))
        doc.remove(at: 1)
        doc.undo()
        try store.saveEdits(doc, for: record)
        let expected = try ImageOutput.encoded(doc.rendered())
        let reopened = CaptureHistory(directory: folder)
        try reopened.load()
        doc = try reopened.document(for: reopened.entries[0])
        XCTAssertEqual(try ImageOutput.encoded(doc.rendered()), expected)
        XCTAssertEqual(doc.annotations[0].textFormat, styled)
        doc.redo()
        XCTAssertEqual(doc.annotations.map { $0.bounds.width }.last, 140)
        doc.undo()
        doc.undo()
        XCTAssertEqual(doc.annotations[0].textFormat?.weight, .semibold)
        for _ in 0..<3 { doc.remove(at: 0) }
        try reopened.saveEdits(doc, for: record)
        let empty = try reopened.document(for: record)
        XCTAssertTrue(empty.annotations.isEmpty)
        XCTAssertTrue(empty.canUndo)
        empty.undo()
        XCTAssertEqual(empty.annotations.count, 1)
    }
}

extension AnnotationEditingTests {
    @MainActor func testCropThroughEditorClipboardFileHistoryAndOriginal() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = CaptureHistory(directory: root.appendingPathComponent("Captures"))
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var shown: Editor?
        let app = AppDelegate(pasteboard: board, history: history, downloads: { root }, present: { shown = $0 as? Editor })
        let original = try image()
        await app.acceptCapture(original, action: .annotate)
        let editor = try XCTUnwrap(shown)
        defer { editor.close() }
        let driver = CanvasDriver(editor: editor), doc = editor.canvas.document
        let windowRoot = try XCTUnwrap(editor.window?.contentView)
        let cropButton = try XCTUnwrap(toolbarButtons(in: windowRoot).first { $0.title == "Recadrer" })
        let step = Annotation.step(CGPoint(x: 125, y: 120), red, 30)
        let outside = Annotation.text("Hors cadre", CGPoint(x: 20, y: 405), red, 18)
        doc.append(step)
        doc.append(outside)
        cropButton.performClick(nil)
        driver.drag(from: .init(x: 80, y: 65), to: .init(x: 430, y: 265))
        let crop = try XCTUnwrap(driver.canvas.cropSelection?.rect)
        XCTAssertEqual(crop.width, 350, accuracy: 2)
        XCTAssertEqual(crop.height, 200, accuracy: 2)
        driver.press("\r", keyCode: 36)
        XCTAssertEqual(doc.cropRect, crop)
        let record = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(record.displayWidth, Int(crop.width))
        XCTAssertEqual(record.displayHeight, Int(crop.height))
        XCTAssertTrue(record.annotationText.isEmpty)
        let thumbnail = try await history.thumbnail(for: record)
        XCTAssertEqual(thumbnail.width, Int(crop.width))
        XCTAssertEqual(thumbnail.height, Int(crop.height))

        // Edit a point in original-image coordinates while the viewport begins away from (0,0).
        driver.canvas.select(.selection)
        driver.drag(from: CGPoint(x: 125, y: 120), to: CGPoint(x: 165, y: 145))
        XCTAssertEqual(doc.annotations[0].bounds.midX, 165, accuracy: 1)
        XCTAssertEqual(doc.annotations[0].bounds.midY, 145, accuracy: 1)
        editor.copy(nil)
        editor.saveCapture(nil)
        let clipboard = try XCTUnwrap(board.data(forType: .png))
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.pathExtension == "png" })
        for data in [clipboard, try Data(contentsOf: file)] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(bitmap.pixelsWide, Int(crop.width))
            XCTAssertEqual(bitmap.pixelsHigh, Int(crop.height))
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(157 - crop.minX), y: Int(crop.maxY - 145))?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.redComponent - color.greenComponent, 0.4)
        }
        let reloaded = CaptureHistory(directory: root.appendingPathComponent("Captures"))
        try reloaded.load()
        let reopened = try reloaded.document(for: reloaded.entries[0])
        XCTAssertEqual(reopened.cropRect, crop)
        XCTAssertEqual(reopened.annotations.count, 2)
        reopened.undo()
        reopened.undo()
        XCTAssertEqual(reopened.cropRect, reopened.bounds)
        XCTAssertEqual(reopened.annotations.map(\.bounds), [step.bounds, outside.bounds])
        reopened.redo()
        XCTAssertEqual(reopened.cropRect, crop)
        cropButton.performClick(nil)
        driver.canvas.restoreCropFrame()
        driver.canvas.cancelOperation(nil)
        XCTAssertEqual(doc.cropRect, crop)
        cropButton.performClick(nil)
        driver.canvas.restoreCropFrame()
        editor.copy(nil)
        XCTAssertEqual(doc.cropRect, doc.bounds)
    }

    @MainActor func testLinkedCaptionMarqueeShiftGroupMoveDeleteAndUndo() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        let doc = ImageDocument(try image())
        let record = CaptureRecord(image: doc.original)
        try await history.archive(record, document: doc)
        let editor = Editor(document: doc, recent: nil, pasteboard: .withUniqueName(), downloads: { root })
        defer { editor.close() }
        editor.onDocumentChange = { try history.saveEdits($0, for: record) }
        let driver = CanvasDriver(editor: editor), canvas = editor.canvas
        let step = CGPoint(x: 110, y: 100)
        canvas.select(.step)
        driver.click(step)
        driver.press("v", keyCode: 9)
        let text = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.first)
        if let field = text.currentEditor() { field.string = "Vérifier" } else { text.stringValue = "Vérifier" }
        canvas.finishText()
        doc.append(.outline(.rectangle, CGRect(x: 155, y: 190, width: 40, height: 35), red, 4))
        doc.append(.blur(CGRect(x: 420, y: 220, width: 35, height: 30)))
        let old = doc.annotations.map(\.bounds)
        XCTAssertEqual(doc.link(at: 0), StepCaption(step: 0, caption: 1))
        canvas.select(.selection)
        driver.drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 210, y: 250))
        XCTAssertEqual(canvas.selectedIndices, IndexSet(0...2))
        driver.mouse(.leftMouseDown, CGPoint(x: 435, y: 234), modifiers: .shift)
        driver.mouse(.leftMouseUp, CGPoint(x: 435, y: 234), modifiers: .shift)
        XCTAssertEqual(canvas.selectedIndices, IndexSet(0...3))
        driver.mouse(.leftMouseDown, CGPoint(x: 435, y: 234), modifiers: .shift)
        driver.mouse(.leftMouseUp, CGPoint(x: 435, y: 234), modifiers: .shift)
        XCTAssertEqual(canvas.selectedIndices, IndexSet(0...2))
        let depth = doc.undoStack.count
        driver.drag(from: step, to: CGPoint(x: 145, y: 117))
        XCTAssertEqual(doc.undoStack.count, depth + 1)
        let moved = doc.annotations.map(\.bounds)
        for i in 0..<3 {
            XCTAssertEqual(moved[i].midX - old[i].midX, 35, accuracy: 0.01)
            XCTAssertEqual(moved[i].midY - old[i].midY, 17, accuracy: 0.01)
        }
        XCTAssertEqual(old[3], moved[3])
        driver.press("\u{7f}", keyCode: 51)
        XCTAssertEqual(doc.annotations.map(\.tool), [.blur])
        doc.undo()
        XCTAssertEqual(doc.annotations.map(\.bounds), moved)
        let reloaded = try history.document(for: record)
        XCTAssertEqual(reloaded.captionLinks, [StepCaption(step: 0, caption: 1)])
        reloaded.undo()
        XCTAssertEqual(reloaded.annotations.map(\.bounds), old)
        reloaded.remove(at: 0)
        XCTAssertEqual(reloaded.annotations.map(\.tool), [.rectangle, .blur])
        reloaded.undo()
        reloaded.detachCaption(at: 1)
        reloaded.replace(at: 0, with: reloaded.annotations[0].offset(dx: 30, dy: 0))
        XCTAssertEqual(reloaded.annotations[1].bounds, old[1])
        reloaded.attachCaption(StepCaption(step: 0, caption: 1))
        XCTAssertEqual(reloaded.link(at: 1)?.step, 0)
        reloaded.undo()
        XCTAssertTrue(reloaded.captionLinks.isEmpty)
    }
}
