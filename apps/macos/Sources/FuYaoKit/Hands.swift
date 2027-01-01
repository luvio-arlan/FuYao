import AppKit

/// 用户自己的手此刻在不在动。只问系统「多久没有输入了」，不看按了什么。
/// 扶摇投给应用的事件不经过硬件，不会被算进来。
enum Hands {
    private static let kinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]

    /// 距离上一次按键、点击或滚动多少秒。
    static var quiet: Double {
        kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    private static var pressing: Bool { CGEventSource.buttonState(.hidSystemState, button: .left) }

    /// 等用户打完这几个字、松开鼠标。最多等两秒，不会一直耗着。
    static func rest() async throws {
        let end = ContinuousClock.now + .seconds(2)
        while pressing || quiet < 0.35, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(40)) }
    }
}
