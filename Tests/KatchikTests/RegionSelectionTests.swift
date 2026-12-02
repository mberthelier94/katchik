import AppKit
import XCTest
@testable import Katchik

final class RegionSelectionTests: XCTestCase {
    private let window = CaptureTarget(kind: .window, rect: CGRect(x: 50, y: 80, width: 580, height: 380))
    private let pane = CaptureTarget(kind: .pane, rect: CGRect(x: 50, y: 80, width: 160, height: 330))
    private let origin = CGPoint(x: 120, y: 160)

    func testClickUsesHighlightedTargetEvenWithJitterOrLatePaneDetection() {
        var gesture = RegionGesture()
        XCTAssertNil(gesture.release(at: origin, time: 0))
        gesture.hover(at: origin, target: window)
        XCTAssertEqual(gesture.region, window.rect)
        gesture.press(at: origin, time: 1, limit: nil)
        gesture.hover(at: origin, target: pane)
        let jitter = CGPoint(x: 122, y: 159)
        gesture.drag(to: jitter, time: 1.05)
        XCTAssertEqual(gesture.release(at: jitter, time: 1.12), window.rect)
        gesture.hover(at: origin, target: pane)
        gesture.press(at: origin, time: 2, limit: nil)
        XCTAssertEqual(gesture.release(at: origin, time: 2.08), pane.rect)
    }

    func testHoldAndImmediateDragUseTheOriginalAnchor() {
        var gesture = RegionGesture()
        let end = CGPoint(x: 84, y: 238)
        let expected = CGRect(x: 84, y: 160, width: 36, height: 78)
        for wait in [0.02, 0.55] {
            gesture.hover(at: origin, target: window)
            gesture.press(at: origin, time: 1, limit: nil)
            if wait > RegionGesture.holdDuration {
                gesture.hold()
                XCTAssertTrue(gesture.drawing)
                XCTAssertEqual(gesture.region?.size, .zero)
            }
            gesture.drag(to: end, time: 1 + wait)
            XCTAssertTrue(gesture.drawing)
            XCTAssertEqual(gesture.region, expected)
            XCTAssertEqual(gesture.release(at: end, time: 1 + wait + 0.01), expected)
        }
        // A held click without a rectangle keeps the highlighted target if there is one.
        gesture.press(at: origin, time: 3, limit: nil)
        XCTAssertEqual(gesture.release(at: origin, time: 3.60), window.rect)
        XCTAssertFalse(gesture.pressed)
        gesture.hover(at: origin, target: nil)
        gesture.press(at: origin, time: 4, limit: nil)
        XCTAssertNil(gesture.release(at: origin, time: 4.60))
        XCTAssertFalse(gesture.pressed)
        gesture.hover(at: origin, target: window)
        gesture.press(at: origin, time: 5, limit: nil)
        XCTAssertEqual(gesture.release(at: origin, time: 5.10), window.rect)
    }

    func testWindowOrderAndQuartzCoordinatesOnOffsetScreens() throws {
        func info(_ id: Int, x: Int, y: Int, owner: Int = 42, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: ["X": x, "Y": y, "Width": 260, "Height": 180]]
        }
        let rows = [info(1, x: -180, y: -40, owner: 123), info(2, x: -180, y: -40, layer: 99),
                    info(3, x: -180, y: -40, alpha: 0), info(6, x: 90, y: 30, layer: Int(CGWindowLevelForKey(.popUpMenuWindow))),
                    info(4, x: -140, y: -20, layer: 3),
                    info(5, x: -180, y: -40)]
        let windows = CaptureWindow.visible(from: rows, desktopTop: 800, excluding: 123)
        XCTAssertEqual(windows.map(\.id), [6, 4, 5])
        XCTAssertEqual(windows.first(where: { $0.frame.contains(CGPoint(x: 104, y: 702)) })?.id, 6)
        let point = CGPoint(x: -80, y: 700)
        let top = try XCTUnwrap(windows.first { $0.frame.contains(point) })
        XCTAssertEqual(top.frame, CGRect(x: -140, y: 640, width: 260, height: 180))
        let left = CaptureDisplay(id: 1, frame: CGRect(x: -1000, y: 300, width: 1000, height: 800), scale: 2)
        let right = CaptureDisplay(id: 2, frame: CGRect(x: 0, y: 0, width: 1100, height: 800), scale: 1)
        let screens = [left, right]
        XCTAssertEqual(CaptureTarget.at(point, window: top, panes: [], displays: screens, singleDisplay: false)?.rect, top.frame)
        XCTAssertEqual(CaptureTarget.at(point, window: top, panes: [], displays: screens, singleDisplay: true)?.rect,
                       CGRect(x: -140, y: 640, width: 140, height: 180))
        XCTAssertEqual(CaptureTarget.at(point, window: nil, panes: [], displays: screens, singleDisplay: true),
                       CaptureTarget(kind: .screen, rect: left.frame))
        var gesture = RegionGesture()
        gesture.press(at: point, time: 0, limit: left.frame)
        XCTAssertEqual(gesture.release(at: CGPoint(x: 20, y: 920), time: 0.10),
                       CGRect(x: -80, y: 700, width: 80, height: 220))
    }

    func testVisuallySeparatedPanesAndTitleBar() throws {
        let w = 600, h = 400
        let ctx = try imageContext(width: w, height: h, colorSpace: nil)
        func fill(_ rect: CGRect, _ shade: CGFloat) {
            ctx.setFillColor(CGColor(gray: shade, alpha: 1))
            ctx.fill(rect)
        }
        fill(CGRect(x: 0, y: 0, width: w, height: h), 0.33)
        fill(CGRect(x: 0, y: 0, width: 148, height: 352), 0.7)
        fill(CGRect(x: 148, y: 0, width: 452, height: 352), 0.98)
        fill(CGRect(x: 148, y: 0, width: 452, height: 114), 0.76)
        let bounds = CGRect(x: -500, y: 200, width: w, height: h)
        let image = try XCTUnwrap(ctx.makeImage())
        let panes = WindowPaneDetector.regions(in: image, windowSize: bounds.size)
        let window = CaptureWindow(id: 7, frame: bounds)
        let display = CaptureDisplay(id: 2, frame: bounds.insetBy(dx: -200, dy: -100), scale: 2)
        func target(dx: CGFloat, dy: CGFloat) throws -> CaptureTarget {
            try XCTUnwrap(CaptureTarget.at(CGPoint(x: bounds.minX + dx, y: bounds.minY + dy), window: window,
                                           panes: panes, displays: [display], singleDisplay: false))
        }
        let sidebar = try target(dx: 45, dy: 175)
        XCTAssertEqual(sidebar.kind, .pane)
        XCTAssertEqual(sidebar.rect.minX, -500, accuracy: 2)
        XCTAssertEqual(sidebar.rect.width, 148, accuracy: 2)
        XCTAssertEqual(sidebar.rect.maxY, 552, accuracy: 2)
        let lower = try target(dx: 350, dy: 30)
        XCTAssertEqual(lower.rect.minY, 200, accuracy: 2)
        XCTAssertEqual(lower.rect.height, 114, accuracy: 2)
        let upper = try target(dx: 350, dy: 180)
        XCTAssertEqual(upper.rect.minY, 314, accuracy: 2)
        XCTAssertEqual(upper.rect.maxY, 552, accuracy: 2)
        XCTAssertEqual(try target(dx: 45, dy: 390), CaptureTarget(kind: .window, rect: bounds))
    }

    func testInteriorFrameUnderThePointerDoesNotTakeTheRestOfTheWindow() throws {
        let frame = CGRect(x: 0, y: 0, width: 640, height: 420)
        let ctx = try imageContext(width: 640, height: 420, colorSpace: nil)
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
        ctx.fill(frame)
        let card = CGRect(x: 148, y: 82, width: 280, height: 150)
        ctx.setFillColor(CGColor(gray: 0.66, alpha: 1))
        ctx.fill(card)
        ctx.setStrokeColor(CGColor(gray: 0.16, alpha: 1))
        ctx.setLineWidth(2)
        ctx.stroke(card)
        let panes = WindowPaneDetector.regions(in: try XCTUnwrap(ctx.makeImage()), windowSize: frame.size)
        let window = CaptureWindow(id: 5, frame: frame)
        let display = CaptureDisplay(id: 1, frame: frame, scale: 1)
        let target = try XCTUnwrap(CaptureTarget.at(CGPoint(x: card.midX, y: card.midY), window: window, panes: panes,
                                                   displays: [display], singleDisplay: false))
        XCTAssertEqual(target.kind, .pane)
        XCTAssertEqual(target.rect.minX, card.minX, accuracy: 3)
        XCTAssertEqual(target.rect.maxY, card.maxY, accuracy: 3)
        XCTAssertEqual(target.rect.width, card.width, accuracy: 4)
        XCTAssertEqual(target.rect.height, card.height, accuracy: 4)
        XCTAssertEqual(CaptureTarget.at(CGPoint(x: 25, y: 110), window: window, panes: panes,
                                        displays: [display], singleDisplay: false)?.kind, .window)
    }

    func testOrdinaryTextAndRepeatedRowsDoNotCreatePanes() throws {
        let size = CGSize(width: 480, height: 350)
        let ctx = try imageContext(width: 480, height: 350, colorSpace: nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        XCTAssertTrue(WindowPaneDetector.regions(in: try XCTUnwrap(ctx.makeImage()), windowSize: size).isEmpty)
        for y in stride(from: 16, to: 340, by: 22) {
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: 480, height: 1))
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 20, y: y + 5, width: 172, height: 5))
        }
        XCTAssertTrue(WindowPaneDetector.regions(in: try XCTUnwrap(ctx.makeImage()), windowSize: size).isEmpty)
    }
}
