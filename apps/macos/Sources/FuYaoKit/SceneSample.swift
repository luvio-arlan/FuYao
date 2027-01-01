import Foundation

/// A local-only stamp. No process handle, document URL or element value enters this record.
struct SceneSample: Codable, Equatable, Sendable {
    let frameId: UInt64
    let capturedAt: UInt64
    let instance: UInt64
    let focusEpoch: UInt64
    let maskRev: UInt32
    let windowId: String

    var valid: Bool {
        frameId > 0 && capturedAt > 0 && instance > 0 && focusEpoch > 0 && maskRev == 1
            && (1...128).contains(windowId.utf8.count)
            && windowId.utf8.allSatisfy { b in
                (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || b == 45 || b == 95
            }
    }

    var json: [String: Any] {
        ["frameId": frameId, "capturedAt": capturedAt, "instance": instance,
         "focusEpoch": focusEpoch, "maskRev": maskRev, "windowId": windowId]
    }

    func agrees(with value: Any?) -> Bool {
        guard valid, let d = value as? [String: Any], d.count == 6,
              d["windowId"] as? String == windowId else { return false }
        // Read the already parsed envelope in place. NSNumber otherwise treats
        // true, 1.0 and 1 as equal. Only integer representations are accepted.
        func matches(_ key: String, _ n: UInt64) -> Bool {
            guard let number = d[key] as? NSNumber else { return false }
            switch String(cString: number.objCType) {
            case "I", "L", "Q", "S": return number.uint64Value == n
            case "i", "l", "q", "s": return number.int64Value >= 0 && number.uint64Value == n
            default: return false
            }
        }
        return matches("frameId", frameId) && matches("capturedAt", capturedAt)
            && matches("instance", instance) && matches("focusEpoch", focusEpoch)
            && matches("maskRev", UInt64(maskRev))
    }
}

/// One monotonic timeline per host. A repeated focus after an observed interruption
/// is a new epoch. An OCR extension gets a new frame number and keeps the old age.
struct SceneClock<Focus: Equatable> {
    private var frame: UInt64 = 0
    private var epoch: UInt64 = 0
    private var last: (instance: UInt64, window: String, focus: Focus)?

    mutating func invalidate() { last = nil }

    mutating func capture(instance: UInt64, window: String, focus: Focus, at: UInt64) -> SceneSample {
        if last?.instance != instance || last?.window != window || last?.focus != focus {
            epoch += 1
            last = (instance, window, focus)
        }
        frame += 1
        return .init(frameId: frame, capturedAt: at, instance: instance, focusEpoch: epoch,
                     maskRev: 1, windowId: window)
    }

    func current(_ s: SceneSample) -> Bool {
        last?.instance == s.instance && last?.window == s.windowId && epoch == s.focusEpoch
    }

    /// Losing the live focus signal also ends continuity. A stale
    /// asynchronous reader must never invalidate another scene's epoch.
    mutating func recheck(_ sample: SceneSample, focus: Focus?) -> Bool {
        guard current(sample) else { return false }
        guard let focus, let last, last.focus == focus else {
            invalidate()
            return false
        }
        return true
    }

    mutating func enrich(_ s: SceneSample) -> SceneSample? {
        guard current(s) else { return nil }
        frame += 1
        return .init(frameId: frame, capturedAt: s.capturedAt, instance: s.instance,
                     focusEpoch: s.focusEpoch, maskRev: s.maskRev, windowId: s.windowId)
    }
}

/// A short-lived handle for one retained platform object. Neither the model nor
/// the element's textual label can create this handle.
struct SceneAnchor: Codable, Sendable, Equatable {
    let sample: SceneSample
    let objectId: String
    var json: [String: Any] { ["sample": sample.json, "objectId": objectId] }
}

struct ControlPermit: Codable, Equatable, Sendable {
    let taskId: String
    let instrRev, epoch: UInt64
    let actionId: String
    let corrId: UInt64
    let payloadHash: String
    let issuedAt, expiresAt: UInt64
    let anchor: SceneAnchor?

    func matches(_ d: CoreCommand.Dispatch) -> Bool {
        guard !taskId.isEmpty, instrRev > 0, epoch > 0, !payloadHash.isEmpty,
              !actionId.isEmpty, actionId == d.actionId, corrId > 0, corrId == d.corrId,
              expiresAt > issuedAt else { return false }
        let needs = ["click","type","press_key","scroll","invoke_menu","arrange_window"].contains(d.verb)
            || ["element","point","window","selection"].contains(d.target.kind)
        if let anchor {
            return needs && anchor.sample.valid && anchor.sample.capturedAt <= issuedAt
                && (1...128).contains(anchor.objectId.utf8.count)
        }
        return !needs
    }
}

/// Exactly the envelope handed to the ordered core, also used by the portable
/// end-to-end tests. The later submission time never overwrites AX read time.
enum HostObservation {
    static func make(seq: Int, app: String, sample: SceneSample?, values: [String:String],
                     node: [String:Any]? = nil, now: UInt64) -> [String: Any] {
        var elements: [[String: Any]] = values.map { k, v in
            ["id": k, "role": String(k.prefix { $0 != ":" }), "label": "", "value": v, "enabled": true, "actions": [String](),
             "bounds": ["x": 0, "y": 0, "w": 0, "h": 0], "depth": 0]
        }
        if let node { elements.append(node) }
        return ["seq": seq, "capturedAt": sample?.capturedAt ?? now, "focusEpoch": sample?.focusEpoch ?? 0,
                "appId": app, "windowId": sample?.windowId ?? "", "scope": sample == nil ? "full" : "window",
                "tree": ["elements": elements, "completeness": "partial", "covers": elements.compactMap { $0["id"] as? String }] as [String:Any]]
    }
}
