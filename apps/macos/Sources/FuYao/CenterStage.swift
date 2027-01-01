import AppKit
import FuYaoKit
import Observation
import SwiftUI

/// 写在屏幕上的字。你说的话和扶摇的回答直接写在屏幕中间，没有框，话越短字越大，读完缩小飞回顶上的面板。
/// 表格、代码、很长的文章和要你拿主意的事不走这里，直接在面板里。
@MainActor
final class CenterStage {
    enum Speaker { case you, reply }

    private let engine: TaskEngine
    private let model = StageModel()
    private var window: NSPanel?
    private var typing: Task<Void, Never>?
    private var landing: Task<Void, Never>?
    /// 这一轮已经飞走的，不再回来。
    private var gone: Int?
    private var acted: Int?
    private var goal: [Character] = []
    var number: Int { window?.windowNumber ?? 0 }

    /// 飞向哪里（屏幕坐标，左下角为原点）。
    var home: () -> CGRect? = { nil }
    /// 屏幕上已经有画的地方，字要让开。
    var inked: () -> CGRect? = { nil }
    /// 正在中央显示回答时，面板先不重复同一段话。
    var onHold: (Bool) -> Void = { _ in }

    init(_ engine: TaskEngine) { self.engine = engine }

    func start() { follow() }

    /// 扶摇开始动手了：把中间让出来。
    func stepAside() {
        acted = engine.turn
        if model.speaker != nil { fly() }
    }

    private func follow() {
        // 先把要看的都读一遍，再动手，免得自己的动作又触发自己。
        withObservationTracking {
            _ = (Prefs.shared.center, engine.hearing, engine.micActive, engine.transcript, engine.turn, engine.answer, engine.busy)
            _ = (engine.question?.id, engine.confirmation == nil, engine.consent == nil, engine.interaction)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        refresh()
    }

    private func refresh() {
        let on = Prefs.shared.center
        let hearing = engine.hearing && engine.micActive, words = engine.transcript, turn = engine.turn
        let answer = engine.answer, busy = engine.busy
        let asking = engine.question != nil || engine.confirmation != nil || engine.consent != nil
        // 填表的内容可能是私事，不放大给旁边的人看。
        let secret = engine.question?.localValue == true || engine.interaction == .form
        guard on, !secret else { if model.speaker != nil { fade() }; return }

        if hearing, !words.isEmpty {
            show(.you, Lettering.tail(words))
            return
        }
        if model.speaker == .you {
            // 说完了就飞上去交给面板；被关掉的半句话原地淡出。
            if busy || turn > 0, engine.micActive || busy { fly() } else { fade() }
            return
        }
        guard let answer, !asking, gone != turn, acted != turn || answer.outcome == .done, Self.fits(answer),
              // 刚画完只说一句「画好了」，就别再挡着画。
              !(engine.drawing && answer.text.count < 14) else {
            if model.speaker == .reply { if answer == nil || asking { fade() } else { fly() } }
            return
        }
        show(.reply, Lettering.plain(answer.text), done: answer.outcome == .done)
    }

    /// 站远一点也读得完的才放中间。
    static func fits(_ a: TaskEngine.Answer) -> Bool {
        guard a.outcome == .saying || a.outcome == .done, a.unverified == 0, a.blankCheck == nil, a.reportPosition == nil,
              !a.reportAnswer, a.webSummary == nil else { return false }
        return !a.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Lettering.fits(a.text)
    }

    private func show(_ who: Speaker, _ text: String, done: Bool = true) {
        landing?.cancel()
        let fresh = model.speaker != who || model.leaving
        goal = Array(text)
        if fresh {
            guard open() else { return }
            (model.leaving, model.visible, model.shown, model.finished) = (false, false, "", false)
            (model.speaker, model.zoom) = (who, 1)
            place()
            if who == .reply { onHold(true) }
            withAnimation(still ? nil : .spring(response: 0.42, dampingFraction: 0.82)) { model.visible = true }
        }
        model.finished = who == .reply && done
        let size = Lettering.size(text, settled: done, widest: model.widest)
        if fresh || size < model.size { model.size = size } else if done, size > model.size {
            // 写完才知道只有这么短，就顺势放大，不跳一下。
            model.zoom = model.size / size
            model.size = size
            withAnimation(still ? nil : .spring(response: 0.5, dampingFraction: 0.86)) { model.zoom = 1 }
        }
        if done, who == .reply { goal = Array(Lettering.broken(text, size: model.size, widest: model.widest)) }
        model.column = done ? Lettering.column(text, size: model.size, widest: model.widest) : model.widest
        type()
    }

    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 追着目标走：落后得多就快一点，识别改口时只重写改掉的那一截。
    private func type() {
        guard typing == nil else { return }
        typing = Task { [weak self] in
            defer { self?.typing = nil }
            while !Task.isCancelled, let self, self.model.speaker != nil, !self.model.leaving {
                let now = Array(self.model.shown)
                let same = zip(now, self.goal).prefix { $0 == $1 }.count
                if same == self.goal.count, now.count == same {
                    if self.model.speaker == .you { return }
                    if self.model.finished { self.rest(); return }
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                let left = self.goal.count - same
                let step = self.still ? left : max(1, left / 12)
                self.model.shown = String(self.goal.prefix(same + step))
                self.model.behind = same + step < self.goal.count
                try? await Task.sleep(for: .milliseconds(left > 30 ? 16 : 28))
            }
        }
    }

    /// 读得完再走。正在念出声时，等念完。
    private func rest() {
        landing?.cancel()
        let wide = Lettering.wide(String(goal))
        landing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(16, 1.4 + wide * 0.09)))
            let start = ContinuousClock.now
            while !Task.isCancelled, let self, self.engine.speaking, start.duration(to: .now) < .seconds(20) {
                try? await Task.sleep(for: .milliseconds(120))
            }
            if !Task.isCancelled { self?.fly() }
        }
    }

    private func fly() {
        guard model.speaker != nil, !model.leaving, let window else { return }
        landing?.cancel()
        let reply = model.speaker == .reply
        if reply { gone = engine.turn }
        let target = home() ?? CGRect(x: window.frame.midX - 40, y: window.frame.maxY - 60, width: 80, height: 40)
        model.target = CGPoint(x: target.midX - window.frame.minX, y: window.frame.maxY - target.midY)
        let time = still ? 0.16 : 0.5
        // 先向下微沉一点，再加速上去。
        withAnimation(still ? .easeOut(duration: time) : .timingCurve(0.5, -0.22, 0.62, 1, duration: time)) { model.leaving = true }
        landing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time * 0.72))
            guard let self, !Task.isCancelled else { return }
            if reply { self.onHold(false) }
            try? await Task.sleep(for: .seconds(time * 0.5))
            if !Task.isCancelled { self.close() }
        }
    }

    private func fade() {
        landing?.cancel()
        withAnimation(.easeOut(duration: 0.16)) { model.visible = false }
        onHold(false)
        landing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { self?.close() }
        }
    }

    private func close() {
        typing?.cancel()
        window?.orderOut(nil)
        (model.speaker, model.shown, model.leaving, model.visible) = (nil, "", false, false)
        // 收场时可能正好有新的话等着。
        refresh()
    }

    private func open() -> Bool {
        let at = home().map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(at) }) ?? NSScreen.main else { return false }
        let w = window ?? {
            let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.hidesOnDeactivate = false
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.animationBehavior = .none
            let host = NSHostingView(rootView: StageView(model: model))
            host.sizingOptions = []
            host.setAccessibilityHidden(true)
            w.contentView = host
            return w
        }()
        w.setFrame(screen.frame, display: false)
        window = w
        #if FUYAO_DEV
        if DevScript.quiet { DevScript.park(w); return true }
        #endif
        w.orderFrontRegardless()
        return true
    }

    private func place() {
        guard let window else { return }
        let size = window.frame.size
        var at = CGPoint(x: size.width / 2, y: size.height * 0.48)
        model.widest = min(1040, size.width * 0.7)
        // 正在动手时说的话写低一点，别挡住它在操作的地方。
        if engine.busy, model.speaker == .you { at.y = size.height * 0.84 }
        if let r = inked() {
            let box = CGRect(x: at.x - model.widest / 2, y: window.frame.height - at.y - 90, width: model.widest, height: 180).offsetBy(dx: window.frame.minX, dy: window.frame.minY)
            if r.intersects(box) { at.y = size.height * 0.84 }
        }
        model.spot = at
    }
}

@MainActor @Observable
private final class StageModel {
    var speaker: CenterStage.Speaker?
    var shown = ""
    var behind = false
    var finished = false
    var visible = false
    var leaving = false
    var spot = CGPoint.zero
    var target = CGPoint.zero
    var widest: CGFloat = 760
    var column: CGFloat = 760
    var size: CGFloat = 44
    var zoom: CGFloat = 1
}

private struct StageView: View {
    let model: StageModel

    var body: some View {
        let size = model.size, long = size < 32
        ZStack {
            if let who = model.speaker {
                Text(ink(model.shown, dim: who == .you))
                    .font(.system(size: size, weight: size > 40 ? .semibold : .medium))
                    .tracking(size > 40 ? -0.4 : 0)
                    .lineSpacing(size * 0.22)
                    .multilineTextAlignment(long ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    // 字本身不做过渡，不然会有重影。
                    .transaction { $0.animation = nil }
                    .overlay(alignment: .bottomTrailing) {
                        if who == .you || !model.finished || model.behind {
                            Circle().fill(Ink.wind).frame(width: size * 0.3, height: size * 0.3)
                                .phaseAnimator([1.0, 0.62]) { v, k in v.scaleEffect(k).opacity(0.5 + k / 2) } animation: { _ in .easeInOut(duration: 0.5) }
                                .offset(x: size * 0.56, y: -size * 0.36)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .modifier(Within(width: model.column))
                    .scaleEffect(model.zoom)
                    .padding(.horizontal, 84).padding(.vertical, 68)
                    .background { Mist() }
                .blur(radius: model.leaving ? 5 : model.visible ? 0 : 10)
                .scaleEffect(model.leaving ? 0.24 : model.visible ? 1 : 0.86)
                .opacity(model.leaving || !model.visible ? 0 : 1)
                .position(model.leaving ? model.target : model.spot)
                .offset(y: model.visible || model.leaving ? 0 : 18)
            }
        }
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 刚落下的几个字由浅到深，像墨正在显出来。
    private func ink(_ s: String, dim: Bool) -> AttributedString {
        var a = AttributedString(s)
        guard model.behind || dim else { return a }
        let n = a.characters.count
        for i in 0..<min(4, n) {
            let from = a.characters.index(a.endIndex, offsetBy: -(i + 1)), to = a.characters.index(after: from)
            a[from..<to].foregroundColor = Ink.text.opacity([0.3, 0.52, 0.74, 0.9][i])
        }
        return a
    }
}

/// 最多这么宽，短的话就只占自己那么宽，后面的柔光才贴着字走。
private struct Within: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View { Hug(width: width) { content } }

    private struct Hug: SwiftUI.Layout {
        let width: CGFloat
        private func ask(_ p: ProposedViewSize) -> ProposedViewSize { .init(width: min(width, p.width ?? width), height: nil) }
        func sizeThatFits(proposal p: ProposedViewSize, subviews: LayoutSubviews, cache _: inout ()) -> CGSize { subviews[0].sizeThatFits(ask(p)) }
        func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews: LayoutSubviews, cache _: inout ()) { subviews[0].place(at: b.origin, proposal: ask(p)) }
    }
}

/// 字后面一层边缘化开的柔光。没有框，深浅背景上都读得清。
private struct Mist: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if solid || contrast == .increased {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Ink.glass).padding(20)
        } else {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Ink.glass.opacity(0.74))
            }
            .mask {
                RoundedRectangle(cornerRadius: 54, style: .continuous).fill(.white).padding(50).blur(radius: 24)
            }
        }
    }
}

// MARK: - 发送

/// 一次发送的动画。文字变糊、上浮、收向中间，输入栏缩成一朵花，
/// 花下鼓出一滴，颈部拉断，再摊开成正在做什么的小条。
struct LaunchView: View {
    let launch: PanelState.Launch
    let width: CGFloat
    /// 小条最后有多宽。
    let caption: CGFloat
    static let duration = 0.92
    static let height: CGFloat = 92

    var body: some View {
        TimelineView(.animation) { clock in
            let t = clock.date.timeIntervalSince(launch.at) / Self.pace
            ZStack(alignment: .top) {
                goo(t)
                Text(verbatim: launch.text).font(.system(size: 16)).lineLimit(1)
                    .frame(maxWidth: width - 40)
                    .scaleEffect(x: 1 - 0.42 * ease(t, 0, 0.3), y: 1 - 0.2 * ease(t, 0, 0.3))
                    .blur(radius: 9 * ease(t, 0.02, 0.28))
                    .opacity(1 - ease(t, 0.08, 0.3))
                    .offset(y: 16 - 15 * ease(t, 0, 0.32))
                Bloom(mood: .at(1, busy: true)).frame(width: 23, height: 20)
                    .scaleEffect(0.5 + 0.5 * ease(t, 0.26, 0.5)).opacity(ease(t, 0.26, 0.44))
                    .offset(y: 10)
            }
            .frame(width: width, height: Self.height, alignment: .top)
        }
        .accessibilityHidden(true)
    }

    #if FUYAO_DEV
    private static let pace = Double(ProcessInfo.processInfo.environment["FUYAO_SLOW"] ?? "") ?? 1
    #else
    private static let pace = 1.0
    #endif
    static var seconds: Double { duration * pace }

    private func goo(_ t: Double) -> some View {
        Canvas { c, size in
            let mid = size.width / 2
            let shut = ease(t, 0.06, 0.4)
            let w = width + (40 - width) * shut, h = 50 - 10 * shut
            let head = CGRect(x: mid - w / 2, y: 0, width: w, height: h)
            // 花下的一滴：先鼓出来，越走越快，断开后横着摊开。
            let out = ease(t, 0.3, 0.56), flat = ease(t, 0.58, 0.9)
            let r = 6 + 9 * out
            let y = 30 + (65 - 30) * out
            let dw = 2 * r + (caption - 2 * r) * flat, dh = 2 * r + (36 - 2 * r) * flat
            let drop = CGRect(x: mid - dw / 2, y: y - dh / 2, width: dw, height: dh)
            c.addFilter(.shadow(color: Ink.shade.opacity(0.16), radius: 9, y: 4))
            c.drawLayer { g in
                g.addFilter(.alphaThreshold(min: 0.5, color: Ink.glass.opacity(0.94)))
                g.addFilter(.blur(radius: 5 * (1 - 0.9 * flat) * ease(t, 0.24, 0.34) + 0.01))
                g.drawLayer { k in
                    k.fill(Capsule().path(in: head), with: .color(.black))
                    if t > 0.3 { k.fill(Capsule().path(in: drop), with: .color(.black)) }
                }
            }
        }
        .frame(width: width, height: Self.height)
    }

    private func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }
}

/// 打字交代的事正在办：花在上，做到哪一步写在下面。
struct WorkingHead: View {
    let engine: TaskEngine
    let ui: PanelState
    let limit: CGFloat

    private var petal: Int {
        switch engine.phase {
        case .looking: 1
        case .thinking: 2
        case .working: 2
        case .answering: 4
        default: 3
        }
    }

    var body: some View {
        VStack(spacing: 7) {
            Button(action: ui.expand) {
                Bloom(mood: .at(petal, busy: true)).frame(width: 23, height: 20)
                    .frame(width: 40, height: 40).glass(20, milk: 0.7, lift: 0.6)
            }
            .buttonStyle(PressStyle())
            .help(L("展开扶摇", "Expand FuYao")).accessibilityLabel(L("展开扶摇", "Expand FuYao"))
            SessionCaption(engine: engine, ui: ui, compact: true, limit: limit)
        }
    }
}
