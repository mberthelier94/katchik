import AppKit
import Carbon.HIToolbox
import ImageIO
import XCTest
@testable import Katchik

final class KatchikTests: XCTestCase {
    private func sample(width: Int = 400, height: Int = 240) throws -> CGImage {
        let context = try imageContext(width: width, height: height, colorSpace: nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        return try XCTUnwrap(context.makeImage())
    }

    private func decode(_ data: Data?) throws -> CGImage {
        let data = try XCTUnwrap(data)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    // Sample a single pixel in the same bottom-left coordinate system as the editor.
    private func rgb(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: image.height - 1 - y, width: 1, height: 1)))
        let context = try imageContext(width: 1, height: 1, colorSpace: nil)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 3))
    }

    func testOriginalPixelsAndOverlayGeometry() throws {
        let original = try sample()
        let doc = ImageDocument(original)
        XCTAssertTrue(try doc.rendered() === original)
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        doc.append(.outline(.rectangle, CGRect(x: 20, y: 30, width: 90, height: 40), red, 6))
        doc.append(.outline(.oval, CGRect(x: 140, y: 100, width: 80, height: 60), red, 6))
        let expected = try decode(ImageOutput.encoded(doc.rendered()))
        XCTAssertEqual([expected.width, expected.height], [400, 240])
        XCTAssertEqual(try rgb(expected, x: 4, y: 4), [0, 0, 255])
        XCTAssertEqual(try rgb(expected, x: 21, y: 48), [255, 0, 0])
        XCTAssertEqual(try rgb(expected, x: 38, y: 48), [255, 255, 255])
        XCTAssertEqual(try rgb(expected, x: 180, y: 157), [255, 0, 0])
        XCTAssertEqual(try rgb(expected, x: 143, y: 103), [255, 255, 255])
        XCTAssertEqual(try rgb(expected, x: 180, y: 130), [255, 255, 255])
        doc.undo()
        XCTAssertEqual(try rgb(doc.rendered(), x: 180, y: 157), [255, 255, 255])
        doc.redo()
        XCTAssertEqual(try rgb(doc.rendered(), x: 180, y: 157), [255, 0, 0])
        doc.undo()
        doc.append(.text("Été", CGPoint(x: 200, y: 200), red, 24))
        XCTAssertFalse(doc.canRedo)
        let rendered = try doc.rendered()
        let context = try imageContext(width: rendered.width, height: rendered.height, colorSpace: nil)
        context.draw(rendered, in: doc.bounds)
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        let ink = (35..<72).flatMap { row in
            (200..<252).map { col in data[row * context.bytesPerRow + 4 * col + 1] }
        }
        XCTAssertGreaterThan(ink.filter { $0 < 100 }.count, 50)
    }

    @MainActor func testEditorMouseAndTextThroughCopyAndSave() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = Editor(image: try sample(), pasteboard: board, downloads: { folder })
        let window = try XCTUnwrap(editor.window)
        defer { window.close() }
        let canvas = editor.canvas
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = canvas.imageFrame
        XCTAssertGreaterThan(frame.width, 100)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            let point = CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
            return NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                                      timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown, 0.6, 0.7))
        canvas.mouseUp(with: event(.leftMouseUp, 0.2, 0.3))
        XCTAssertEqual(canvas.document.annotations.count, 1)
        canvas.select(.text)
        canvas.mouseDown(with: event(.leftMouseDown, 0.1, 0.9))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.first)
        if let text = field.currentEditor() { text.string = "Vérifié" } else { field.stringValue = "Vérifié" }
        editor.copy(nil) // Export must include text even before Return was pressed.
        XCTAssertEqual(canvas.document.annotations.count, 2)
        let copied = try decode(board.data(forType: .png))
        let tiff = try decode(board.data(forType: .tiff))
        XCTAssertEqual([copied.width, tiff.height], [400, 240])
        editor.saveCapture(nil)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), board.data(forType: .png))
        canvas.mouseDown(with: event(.leftMouseDown, 0.3, 0.8))
        canvas.cancelOperation(nil)
        XCTAssertEqual(canvas.document.annotations.count, 2)
    }

    func testSavesInTheSameSecondPreserveBothImages() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date()
        let first = try ImageOutput.save(sample(), into: folder, at: date)
        let second = try ImageOutput.save(sample(width: 11, height: 12), into: folder, at: date)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try decode(Data(contentsOf: first)).width, 400)
        XCTAssertEqual(try decode(Data(contentsOf: second)).width, 11)
    }

    func testSelectionCoordinatesOnASecondaryRetinaScreen() {
        let screen = CaptureDisplay(id: 12, frame: CGRect(x: -1000, y: 350, width: 1000, height: 800), scale: 2)
        let region = CGRect(between: CGPoint(x: -600, y: 1000), and: CGPoint(x: -800, y: 900))
        XCTAssertEqual(screen.sourceRect(for: region), CGRect(x: 200, y: 150, width: 200, height: 100))
    }

    func testReadoutMatchesOutputAcrossDifferentDisplayScales() {
        let left = CaptureDisplay(id: 1, frame: CGRect(x: -1200, y: 0, width: 1200, height: 900), scale: 1)
        let right = CaptureDisplay(id: 2, frame: CGRect(x: 0, y: 0, width: 1500, height: 900), scale: 2)
        let displays = [left, right]
        let same = CGRect(x: -220, y: 40, width: 200, height: 65)
        XCTAssertEqual(CaptureDisplay.outputSize(for: same, on: displays), CGSize(width: 200, height: 65))
        let spanning = CGRect(x: -80, y: 40, width: 200, height: 65)
        XCTAssertEqual(CaptureDisplay.outputSize(for: spanning, on: displays), CGSize(width: 400, height: 130))
        XCTAssertNil(CaptureDisplay.outputSize(for: same.offsetBy(dx: 5_000, dy: 0), on: displays))
        let mirror = CaptureDisplay(id: 3, frame: left.frame, scale: 2)
        XCTAssertEqual(CaptureDisplay.outputSize(for: same, on: [left, mirror]), CGSize(width: 200, height: 65))
    }

    @MainActor func testExclusiveHotkeyReplacementAndPersistence() async throws {
        _ = NSApplication.shared
        let suite = "fr.lumafr.declic.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modifiers = UInt32(cmdKey | optionKey | shiftKey | controlKey)
        let original = Shortcut(key: UInt32(kVK_F16), modifiers: modifiers)
        let copy = Shortcut(key: UInt32(kVK_F17), modifiers: modifiers)
        let next = Shortcut(key: UInt32(kVK_F18), modifiers: modifiers)
        try defaults.set(JSONEncoder().encode(original), forKey: CaptureAction.annotate.preferenceKey)
        try defaults.set(JSONEncoder().encode(copy), forKey: CaptureAction.copy.preferenceKey)
        let manager = GlobalShortcuts(defaults: defaults)
        manager.start()
        defer { manager.stop() }
        XCTAssertTrue(manager.isActive(.annotate))
        XCTAssertThrowsError(try manager.set(copy, for: .annotate))
        XCTAssertThrowsError(try manager.set(Shortcut(key: UInt32(kVK_ANSI_C), modifiers: 0), for: .annotate))
        var occupied: EventHotKeyRef?
        let result = RegisterEventHotKey(next.key, next.modifiers, EventHotKeyID(signature: 1, id: 8),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &occupied)
        XCTAssertEqual(result, noErr)
        XCTAssertThrowsError(try manager.set(next, for: .annotate))
        XCTAssertEqual(manager.shortcut(for: .annotate), original)
        XCTAssertTrue(manager.isActive(.annotate))
        if let occupied { UnregisterEventHotKey(occupied) }
        try manager.set(next, for: .annotate)
        manager.stop()
        let reload = GlobalShortcuts(defaults: defaults)
        reload.start()
        defer { reload.stop() }
        XCTAssertTrue(reload.isActive(.annotate))
        XCTAssertEqual(reload.shortcut(for: .annotate), next)
        XCTAssertEqual(reload.shortcut(for: .copy), copy)
    }
}

extension KatchikTests {
    func testUnannotatedCropKeepsTheOriginalPixelsAndCanExpandAgain() throws {
        let doc = ImageDocument(try sample(width: 60, height: 40))
        let crop = CGRect(x: 3, y: 4, width: 20, height: 9)
        doc.setCrop(crop)
        let result = try doc.rendered()
        XCTAssertEqual(result.width, 20)
        XCTAssertEqual(result.height, 9)
        XCTAssertEqual(try rgb(result, x: 1, y: 1), [0, 0, 255])
        XCTAssertEqual(try rgb(result, x: 12, y: 1), [255, 255, 255])
        var selection = CropSelection(rect: crop)
        selection.begin(at: CGPoint(x: crop.maxX, y: crop.maxY), radius: 2, in: doc.bounds)
        selection.update(to: CGPoint(x: 40, y: 21), in: doc.bounds)
        selection.end()
        doc.setCrop(selection.rect)
        XCTAssertEqual(doc.cropRect, CGRect(x: 3, y: 4, width: 37, height: 17))
        doc.undo()
        XCTAssertEqual(doc.cropRect, crop)
        doc.undo()
        XCTAssertTrue(try doc.rendered() === doc.original)
    }
}
