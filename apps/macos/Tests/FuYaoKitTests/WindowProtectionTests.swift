import AppKit
import XCTest
@testable import FuYaoKit

final class WindowProtectionTests: XCTestCase {
    private let bounds = CGRect(x: -514, y: -310, width: 400, height: 240)

    @MainActor
    func testScopedAccessNeverFallsBackToProcessWideTrust() throws {
        let key = "scoped-option" as CFString
        let app = "example.practice" as CFString
        for ask in [false, true] {
            XCTAssertNil(AX.scopedOptions(nil, target: app, ask: ask))
            XCTAssertNil(AX.scopedOptions(key, target: nil, ask: ask))
            XCTAssertNil(AX.scopedOptions(key, target: "" as CFString, ask: ask))
            let options = try XCTUnwrap(AX.scopedOptions(key, target: app, ask: ask))
            XCTAssertEqual(options.count, 2)
            XCTAssertEqual(options["scoped-option"] as? String, "example.practice")
            XCTAssertEqual(options.values.compactMap { $0 as? Bool }, [ask])
        }
    }

    @MainActor
    func testNewConversationDoesNotInheritThePaintedWindow() {
        let actuator = Actuator()
        actuator.painted = 103
        actuator.ends["old"] = .init(point: .zero)
        actuator.forget()
        XCTAssertNil(actuator.painted)
        XCTAssertTrue(actuator.ends.isEmpty)
        XCTAssertFalse(actuator.gaze.watching)
    }

    private var shot: Scan.Shot {
        var s = Scan.Shot()
        s.windowKey = "document-one"
        s.pid = 10
        s.window = "Form"
        s.elements = [.init(role: "AXWindow"), .init(role: "AXTextField", edit: true, secret: true),
                      .init(role: "AXButton", label: "Done")]
        s.frames = [bounds, CGRect(x: -500, y: -300, width: 100, height: 30),
                    CGRect(x: -480, y: -135, width: 50, height: 30)]
        return s
    }

    func testIncompleteOrMisalignedSnapshotsCannotDescribeRedactions() throws {
        var s = shot
        s.partial = true
        XCTAssertNil(WindowCapture.Protection(s, bounds))
        s = shot
        s.frames[1] = .null
        XCTAssertNil(WindowCapture.Protection(s, bounds))
        s = shot
        s.frames[1] = CGRect(x: 0, y: 0, width: 0, height: 0)
        XCTAssertNil(WindowCapture.Protection(s, bounds))
        s = shot
        s.frames.removeLast()
        XCTAssertNil(WindowCapture.Protection(s, bounds))
        XCTAssertNil(WindowCapture.Protection(shot, bounds.offsetBy(dx: 10, dy: 5)))
        s = shot
        s.windowKey = ""
        XCTAssertNil(WindowCapture.Protection(s, bounds))
    }

    func testShiftedFieldOrDifferentWindowInvalidatesImageEvenWithTheSameTitle() throws {
        let expected = try XCTUnwrap(WindowCapture.Protection(shot, bounds))
        XCTAssertEqual(expected.areas, [shot.frames[1]])
        var changed = shot
        changed.frames[1].origin.y += 4
        XCTAssertNotEqual(expected, WindowCapture.Protection(changed, bounds))
        changed = shot
        changed.elements[1].secret = false
        XCTAssertNotEqual(expected, WindowCapture.Protection(changed, bounds))
        changed = shot
        changed.pid += 1
        XCTAssertNotEqual(expected, WindowCapture.Protection(changed, bounds))
        changed = shot
        changed.windowKey = "document-two"
        XCTAssertNotEqual(expected, WindowCapture.Protection(changed, bounds))
        changed = shot
        changed.elements[2].label = "Done 2"
        XCTAssertEqual(expected, WindowCapture.Protection(changed, bounds))
    }

    func testOffscreenFieldCannotBeMistakenForAnUnlocatedField() throws {
        var hidden = shot
        hidden.elements[1].shown = false
        hidden.frames[1].origin.y -= 600
        XCTAssertEqual(WindowCapture.Protection(hidden, bounds)?.areas, [])
        hidden.frames[1] = .null
        XCTAssertNil(WindowCapture.Protection(hidden, bounds))
    }

    func testPixelMaskCoversCorrectEdgeOnSecondaryDisplayAtTwoScales() throws {
        for scale in [1, 2] {
            let w = 400 * scale, h = 240 * scale
            let canvas = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            canvas.setFillColor(CGColor(gray: 1, alpha: 1))
            canvas.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let source = try XCTUnwrap(canvas.makeImage())
            let plan = try XCTUnwrap(WindowCapture.Protection(shot, bounds))
            let image = try XCTUnwrap(plan.redacted(source))
            func value(_ x: Int, _ y: Int) throws -> UInt8 {
                let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x * scale, y: y * scale, width: 1, height: 1)))
                let c = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return try XCTUnwrap(c.data).load(as: UInt8.self)
            }
            XCTAssertLessThan(try value(14, 10), 110)
            XCTAssertLessThan(try value(113, 39), 110)
            XCTAssertLessThan(try value(62, 20), 110)
            XCTAssertGreaterThan(try value(62, 220), 220)
            XCTAssertGreaterThan(try value(250, 20), 220)
        }
    }
}
