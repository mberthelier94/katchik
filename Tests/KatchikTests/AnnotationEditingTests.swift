import AppKit
import CoreText
import XCTest
@testable import Katchik

@MainActor private struct CanvasDriver {
    let editor: Editor
    var canvas: AnnotationCanvas { editor.canvas }

    func mouse(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1) {
        let window = editor.window!
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = canvas.imageFrame
        let scale = frame.width / canvas.document.bounds.width
        let local = CGPoint(x: frame.minX + p.x * scale, y: frame.minY + p.y * scale)
        let event = NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil), modifierFlags: [],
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
}

final class AnnotationEditingTests: XCTestCase {
    private let red = CGColor(srgbRed: 0.9, green: 0, blue: 0, alpha: 1)

    private func image() throws -> CGImage {
        let ctx = try imageContext(width: 640, height: 420, colorSpace: nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 420))
        return try XCTUnwrap(ctx.makeImage())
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
        let inspector = try XCTUnwrap(editor.window?.contentView?.subviews.compactMap { $0 as? TextInspector }.first)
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

    @MainActor func testSelectingTextKeepsCanvasStillUntilMouseUpAndCopyFeedbackClearsOnEdit() throws {
        _ = NSApplication.shared
        let text = Annotation.text("À corriger", CGPoint(x: 70, y: 300), red, TextFormat(size: 28))
        let doc = ImageDocument(try image(), annotations: [text])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = Editor(document: doc, recent: nil, pasteboard: board, downloads: { FileManager.default.temporaryDirectory })
        defer { editor.close() }
        let root = try XCTUnwrap(editor.window?.contentView)
        let inspector = try XCTUnwrap(root.subviews.compactMap { $0 as? TextInspector }.first)
        let driver = CanvasDriver(editor: editor)
        func buttons(in view: NSView) -> [ToolbarButton] {
            view.subviews.compactMap { $0 as? ToolbarButton } + view.subviews.flatMap { buttons(in: $0) }
        }
        let controls = buttons(in: root)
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
        XCTAssertLessThan(driver.canvas.frame.height, initialHeight)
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
