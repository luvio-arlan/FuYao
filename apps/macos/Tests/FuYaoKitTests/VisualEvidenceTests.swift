import XCTest
@testable import FuYaoKit

final class VisualEvidenceTests: XCTestCase {
    private let rect = CGRect(x: -1230, y: 120, width: 1024, height: 540)
    private func sample(_ frame: UInt64, instance: UInt64 = 3, focus: UInt64 = 4,
                        window: String = "doc", mask: UInt32 = 1) -> SceneSample {
        .init(frameId: frame, capturedAt: 8000 + frame, instance: instance, focusEpoch: focus,
              maskRev: mask, windowId: window)
    }

    func testFocusReadBetweenTwoScansInvalidatesAVisualEpoch() {
        var clock = SceneClock<Int>()
        let old = clock.capture(instance: 3, window: "doc", focus: 7, at: 8000)
        XCTAssertTrue(clock.recheck(old, focus: 7))
        XCTAssertFalse(clock.recheck(old, focus: 9))
        XCTAssertFalse(clock.recheck(old, focus: 7))
        let next = clock.capture(instance: 3, window: "doc", focus: 7, at: 8001)
        XCTAssertNotEqual(next.focusEpoch, old.focusEpoch)
        // A late worker cannot retire the new observation.
        XCTAssertFalse(clock.recheck(old, focus: nil))
        XCTAssertTrue(clock.recheck(next, focus: 7))
        XCTAssertFalse(clock.recheck(next, focus: nil))
        XCTAssertFalse(clock.current(next))
    }

    func testCoLocatedWindowWithUnknownTitleIsStillAmbiguous() {
        let a = CaptureCandidate(pid: 8, frame: rect, title: "Active", layer: 0)
        let b = CaptureCandidate(pid: 8, frame: rect, title: "", layer: 0)
        let other = CaptureCandidate(pid: 8, frame: rect, title: "Other", layer: 0)
        let behind = CaptureCandidate(pid: 9, frame: rect, title: "Active", layer: 0)
        let elevated = CaptureCandidate(pid: 8, frame: rect, title: "Active", layer: 3)
        func match(_ c: [CaptureCandidate]) -> Int? {
            CaptureCandidate.match(c, pid: 8, frame: rect, title: "Active")
        }
        XCTAssertEqual(match([other, a, behind, elevated]), 1)
        XCTAssertEqual(match([b]), 0)
        XCTAssertNil(match([a, b]))
        XCTAssertNil(match([b, a]))
        XCTAssertNil(match([a, a]))
        XCTAssertNil(match([other, behind, elevated]))
        XCTAssertNil(CaptureCandidate.match([a, other], pid: 8, frame: rect, title: ""))
    }

    func testOneImageCannotBeReboundToACompatibleLaterScan() throws {
        let camera = sample(2), observed = sample(3)
        let original = try XCTUnwrap(VisualEvidence(camera: camera, window: 83, rect: rect, at: 8003))
        XCTAssertFalse(original.accepts(observed, window: 83, rect: rect, now: 8004, allowed: true))
        let bound = try XCTUnwrap(original.attach(observed))
        XCTAssertTrue(bound.accepts(observed, window: 83, rect: rect, now: 8003, allowed: true))
        XCTAssertTrue(bound.accepts(observed, window: 83, rect: rect, now: 10502.99, allowed: true))
        for now in [8002, 10503, .infinity, -.infinity, .nan] as [Double] {
            XCTAssertFalse(bound.accepts(observed, window: 83, rect: rect, now: now, allowed: true))
        }
        XCTAssertFalse(bound.accepts(observed, window: 83, rect: rect, now: 8005, allowed: false))
        XCTAssertFalse(bound.accepts(observed, window: 82, rect: rect, now: 8005, allowed: true))
        XCTAssertFalse(bound.accepts(observed, window: 83, rect: rect.offsetBy(dx: 0, dy: 1), now: 8005, allowed: true))
        XCTAssertFalse(bound.accepts(sample(4), window: 83, rect: rect, now: 8005, allowed: true))
        XCTAssertNil(bound.attach(sample(4)))
        // A camera read can also follow the scan it illustrates.
        XCTAssertNotNil(original.attach(sample(1)))
    }

    func testIndependentObservationChangesInvalidateAPicture() throws {
        let source = try XCTUnwrap(VisualEvidence(camera: sample(2), window: 9, rect: rect, at: 8100))
        let a = try XCTUnwrap(source.attach(sample(1)))
        for stale in [sample(0), sample(1, instance: 8), sample(1, focus: 8),
                      sample(1, window: "other"), sample(1, mask: 2)] {
            XCTAssertNil(source.attach(stale))
            XCTAssertFalse(a.accepts(stale, window: 9, rect: rect, now: 8100, allowed: true))
        }
        XCTAssertNil(VisualEvidence(camera: sample(2), window: 0, rect: rect, at: 8100))
        XCTAssertNil(VisualEvidence(camera: sample(2), window: 9, rect: .null, at: 8100))
        XCTAssertNil(VisualEvidence(camera: sample(2), window: 9, rect: rect, at: .nan))
        XCTAssertNil(VisualEvidence(camera: sample(2), window: 9, rect: rect, at: 7999))
        let other = try XCTUnwrap(VisualEvidence(camera: sample(2), window: 9, rect: rect, at: 8100))
        XCTAssertNotEqual(source.token, other.token)
        XCTAssertTrue(source.sameWindow(as: other))
        XCTAssertFalse(source.sameWindow(as: try XCTUnwrap(VisualEvidence(camera: sample(2), window: 4, rect: rect, at: 8100))))
    }

    func testTheFreshRereadBeforeATapHasAShorterBudgetThanAnIllustration() throws {
        let capture = try XCTUnwrap(VisualEvidence(camera: sample(8), window: 83, rect: rect, at: 8500))
        XCTAssertTrue(capture.recentForTap(sample(4), now: 8750))
        for t in [8499, 8750.1, .infinity, .nan] as [Double] {
            XCTAssertFalse(capture.recentForTap(sample(4), now: t))
        }
        XCTAssertFalse(capture.recentForTap(sample(4, focus: 10), now: 8600))
        XCTAssertFalse(capture.recentForTap(sample(4, window: "next"), now: 8600))
    }
}
