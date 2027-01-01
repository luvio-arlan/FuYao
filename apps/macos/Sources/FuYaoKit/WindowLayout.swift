import AppKit

/// 窗口的大小和位置。「缩小窗口」是小一圈，不是收进程序坞。
enum WindowLayout: String {
    case smaller, larger, half, fill, left, right, center

    /// 算出新的外框。坐标都以主屏左上角为原点，和控件读数一致。
    func frame(from f: CGRect, in area: CGRect) -> CGRect {
        func sized(_ w: CGFloat, _ h: CGFloat) -> CGRect {
            let w = min(area.width, max(320, w)), h = min(area.height, max(240, h))
            // 围着自己的中心变，再收回屏幕里。
            let x = min(max(area.minX, f.midX - w / 2), area.maxX - w), y = min(max(area.minY, f.midY - h / 2), area.maxY - h)
            return CGRect(x: x, y: y, width: w, height: h).integral
        }
        return switch self {
        case .smaller: sized(f.width * 0.8, f.height * 0.8)
        case .larger: sized(f.width * 1.25, f.height * 1.25)
        case .half: sized(f.width * 0.5, f.height * 0.5)
        case .fill: area.integral
        case .left: CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height).integral
        case .right: CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height).integral
        case .center: CGRect(x: area.midX - f.width / 2, y: max(area.minY, area.midY - f.height / 2), width: f.width, height: f.height).integral
        }
    }

    /// 应用可以有自己的最小尺寸，不必分毫不差，朝着要的方向变了就算。
    func reached(_ now: CGRect, from old: CGRect, goal: CGRect) -> Bool {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 24 }
        return switch self {
        case .smaller, .half: now.width * now.height < old.width * old.height * 0.98
        case .larger: now.width * now.height > old.width * old.height * 1.02 || near(now.width, goal.width) && near(now.height, goal.height)
        case .fill: near(now.width, goal.width) && near(now.height, goal.height)
        case .left, .right: near(now.minX, goal.minX) || near(now.maxX, goal.maxX)
        case .center: near(now.midX, goal.midX)
        }
    }

    var title: String {
        switch self {
        case .smaller: L("把窗口调小", "Make the window smaller")
        case .larger: L("把窗口调大", "Make the window larger")
        case .half: L("把窗口缩到一半", "Shrink the window by half")
        case .fill: L("让窗口铺满屏幕", "Fill the screen")
        case .left: L("把窗口放到左半屏", "Move the window to the left half")
        case .right: L("把窗口放到右半屏", "Move the window to the right half")
        case .center: L("把窗口居中", "Center the window")
        }
    }

    /// 窗口所在那块屏幕里，菜单栏和程序坞之外的地方。
    @MainActor static func area(around f: CGRect) -> CGRect? {
        guard let main = NSScreen.screens.first?.frame.height else { return nil }
        let areas = NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: main - v.maxY, width: v.width, height: v.height)
        }
        func shared(_ r: CGRect) -> CGFloat { let i = r.intersection(f); return i.isNull ? 0 : i.width * i.height }
        return areas.max { shared($0) < shared($1) }
    }

    @MainActor static func set(_ w: AXUIElement, _ r: CGRect) -> Bool {
        var size = r.size, origin = r.origin
        guard let s = AXValueCreate(.cgSize, &size), let p = AXValueCreate(.cgPoint, &origin) else { return false }
        // 先挪再改再挪：靠着屏幕边时，先改大小会被系统截短。
        let a = AX.set(w, kAXPositionAttribute as CFString, p)
        let b = AX.set(w, kAXSizeAttribute as CFString, s)
        AX.set(w, kAXPositionAttribute as CFString, p)
        return a == .success || b == .success
    }
}

extension Actuator {
    func arrange(_ d: CoreCommand.Dispatch) async throws -> Outcome {
        guard let how = WindowLayout(rawValue: d.params["how"] ?? "") else { throw AX.Failure.refused }
        guard let app = workingApp, !app.isTerminated else { throw AX.Failure.noWindow }
        guard AX.may(app.bundleIdentifier) else { throw AX.Failure.notTrusted }
        guard let binding = bindings[d.actionId], binding.window.app == app, binding.current() else { throw AX.Failure.changed }
        let w = binding.window.window
        if AX.attr(w, "AXFullScreen") as Bool? == true {
            AX.set(w, "AXFullScreen" as CFString, kCFBooleanFalse)
            try await Task.sleep(for: .milliseconds(900))
        }
        guard let old = AX.frame(w), let area = WindowLayout.area(around: old) else { throw AX.Failure.noWindow }
        let goal = how.frame(from: old, in: area)
        before[d.actionId] = .framed(binding, old)
        started.insert(d.actionId)
        // 看得见地变过去，不是一下跳过去。
        let steps = 9
        for i in 1...steps {
            let t = Double(i) / Double(steps), k = 1 - pow(1 - t, 3)
            let r = CGRect(x: old.minX + (goal.minX - old.minX) * k, y: old.minY + (goal.minY - old.minY) * k,
                           width: old.width + (goal.width - old.width) * k, height: old.height + (goal.height - old.height) * k)
            try Task.checkCancellation()
            guard binding.current() else { throw AX.Failure.changed }
            guard WindowLayout.set(w, i == steps ? goal : r.integral) else {
                if i == 1 { before[d.actionId] = nil; started.remove(d.actionId) }
                throw AX.Failure.refused
            }
            if Task.isCancelled { break }
            if i < steps { try? await Task.sleep(for: .milliseconds(14)) }
        }
        back[d.actionId] = { AX.frame(w).map { how.reached($0, from: old, goal: goal) } ?? false }
        return Outcome(undoKind: "restore_window")
    }
}
