import Foundation
import XCTest
@testable import FuYaoKit

/// Deterministic fixtures for the Swift → Rust observation boundary. No
/// desktop permission, model weights, screen data or network are involved.
@MainActor
final class ObservationBridgeTests: XCTestCase {
    private func fixture(_ count: Int, visible: Int) -> Scan.Shot {
        var s = Scan.Shot(app: "Registrar", window: "Class report", windowKey: "sample")
        s.elements.append(.init(role: "AXWindow"))
        for i in 0..<count {
            let component = i % 4
            let label = switch component {
            case 0: "Row \(i) / 本学期课程 \(i)"
            case 1: "Student ID \(i)"
            case 2: "Full name \(i)"
            default: "Export"
            }
            s.elements.append(.init(role: ["AXRow","AXStaticText","AXTextField","AXButton"][component],
                                    label: label, press: component == 0 || component == 3,
                                    edit: component == 2, shown: i < visible, parent: component == 0 ? 0 : i/4*4+1))
        }
        return s
    }

    func testStableObservedCountAndWindowChanges() throws {
        let brain = Brain()
        var snapshot = fixture(80,visible:16)
        let first = try brain.observe(snapshot)
        XCTAssertEqual(first["changed"] as? Bool,true)
        XCTAssertEqual(try brain.observe(snapshot)["changed"] as? Bool,false)
        snapshot.windowKey = "same-title-different-document"
        XCTAssertEqual(try brain.observe(snapshot)["changed"] as? Bool,true)
    }

    func testPrivateAndHiddenStringsNeverCrossIntoTheFrame() throws {
        var s = fixture(4,visible:4)
        s.elements[2].value = "Not in view"
        s.elements[2].shown = false
        s.elements[3].label = "Protected label"
        s.elements[3].value = "Secret contents"
        s.elements[3].ident = "Password id"
        s.elements[3].secret = true
        let packet = try ObservationFrame(s)
        let wire = String(decoding: packet.bytes,as:UTF8.self)
        for privatePart in ["Not in view","Protected label","Secret contents","Password id","Student ID 1"] {
            XCTAssertFalse(wire.contains(privatePart))
        }
        XCTAssertTrue(wire.contains("Export"))
    }

    func testCompactAndJSONObservationsHaveIdenticalMeanings() throws {
        let brain = Brain()
        var s = fixture(40, visible: 28)
        s.elements[3].focused = true
        s.elements[3].label = "🕊️ 中文 Name"
        s.elements[3].value = "Zoë 𠮷\n\u{0} \(String(repeating:"☁️",count:120))"
        s.elements[3].ident = "f_1"
        s.elements[7].secret = true
        s.elements[7].value = "never displayed"
        s.elements[18].enabled = false
        s.partial = true
        let first = try brain.observe(s)
        XCTAssertEqual(first["changed"] as? Bool, true)
        XCTAssertEqual((first["focus"] as? [String:Any])?["raw"] as? Int, 3)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s.elements))
        let second = try brain.call("observe", ["windowKey":s.windowKey,
            "snapshot":["app":s.app,"window":s.window,"partial":s.partial,"elements":json] as [String:Any]])
        XCTAssertEqual(second["changed"] as? Bool, false)
        let third = try brain.observe(s)
        XCTAssertEqual(NSDictionary(dictionary: second), NSDictionary(dictionary: third))
    }

    func testInvalidOrCancelledFramesAreNotDelivered() async throws {
        var s = fixture(80, visible: 80)
        s.elements[2].parent = -1
        XCTAssertThrowsError(try ObservationFrame(s))
        s.elements[2].parent = 2
        XCTAssertThrowsError(try ObservationFrame(s))
        s.elements[2].parent = 1
        s.elements[2].value = String(repeating: "x", count: 1_048_577)
        XCTAssertThrowsError(try ObservationFrame(s))
        let shot = fixture(3500, visible:80)
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PreparedScene.prepare(shot)
        }
        do { _ = try await job.value; XCTFail("Cancelled scan was prepared") }
        catch is CancellationError {}
    }

    func testPreparedAndLocalControlObservationsUseTheSameNames() async throws {
        let shot = fixture(500,visible:20)
        let scene = try await PreparedScene.prepare(shot)
        XCTAssertEqual(scene.baseline,Scan.print(of:shot))
        XCTAssertEqual(scene.names,TaskEngine.names(in:shot))
        XCTAssertEqual(scene.frame.bytes,try ObservationFrame(shot).bytes)
    }

    func testSyntheticBenchmark() throws {
        guard ProcessInfo.processInfo.environment["FUYAO_MEASURE_SCENE"] == "1" else {
            throw XCTSkip("Set FUYAO_MEASURE_SCENE=1 with a release build to collect timing.")
        }
        for (n,visible) in [(80,80),(500,500),(3500,3500),(3500,80)] {
            let shot = fixture(n,visible:visible)
            let brain = Brain()
            let reference = Brain()
            var comparison = [Double]()
            var runs = [Double]()
            var client = [Double]()
            let frame = try ObservationFrame(shot)
            for i in 0..<65 {
                let start = DispatchTime.now().uptimeNanoseconds
                let reply = try brain.observe(shot)
                let us = Double(DispatchTime.now().uptimeNanoseconds - start)/1000
                XCTAssertEqual(reply["changed"] as? Bool, i == 0)
                let next = DispatchTime.now().uptimeNanoseconds
                let commit = try brain.observe(frame)
                let commitUs = Double(DispatchTime.now().uptimeNanoseconds - next)/1000
                XCTAssertEqual(commit["changed"] as? Bool,false)
                // The portable JSON protocol remains available for new hosts.
                // Use an independent scene so both paths observe the same
                // sequence of snapshots without sharing change detection.
                let prior = DispatchTime.now().uptimeNanoseconds
                let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(shot.elements))
                let old = try reference.call("observe", ["windowKey":shot.windowKey,
                    "snapshot":["app":shot.app, "window":shot.window, "partial":shot.partial,
                                "elements":json] as [String:Any]])
                let referenceUs = Double(DispatchTime.now().uptimeNanoseconds - prior)/1000
                XCTAssertEqual(NSDictionary(dictionary: reply), NSDictionary(dictionary: old))
                if i >= 5 { runs.append(us); client.append(commitUs); comparison.append(referenceUs) }
            }
            runs.sort()
            client.sort()
            comparison.sort()
            print("BRIDGE n=\(n) shown=\(visible) p50_us=\(Int(runs[30])) p95_us=\(Int(runs[57])) commit_p50_us=\(Int(client[30])) commit_p95_us=\(Int(client[57])) json_p50_us=\(Int(comparison[30])) json_p95_us=\(Int(comparison[57])) bytes=\(frame.bytes.count)")
        }
    }
}
