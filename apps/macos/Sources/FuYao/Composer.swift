import AppKit
import FuYaoKit
import SwiftUI

/// The entire panel is useful with one hand or by voice. Keep the primary target
/// at the trailing edge as its meaning changes from listening to sending to stopping.
struct InputBar: View {
    let engine: TaskEngine
    @Bindable var ui: PanelState
    let hide: () -> Void
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private var hasText: Bool { !ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    @State private var hovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var canStop: Bool { engine.busy || engine.speaking || engine.confirmation != nil || engine.consent != nil }
    private var revealFiles: Bool {
        !engine.materials.isEmpty && (hovered || voiceOver || ui.showFiles || hasText) && !canStop
    }

    var body: some View {
        HStack(spacing: 3) {
            ZStack(alignment: .leading) {
                if ui.draft.isEmpty {
                    Text(prompt).fontWeight(.medium).foregroundStyle(Ink.text.opacity(0.84)).lineLimit(1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                TextField("", text: $ui.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .focused($typing)
                    .lineLimit(1...4)
                    .onSubmit(send)
                    .accessibilityLabel(L("给扶摇的指令", "Command for FuYao"))
                    .accessibilityHint(prompt)
            }
            .font(.system(size: 16, weight: .regular))
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            if revealFiles {
                Button {
                    ui.showFiles.toggle()
                    typing = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "paperclip")
                        Text("\(engine.materials.count)").monospacedDigit()
                    }.font(.fyCaption).foregroundStyle(Ink.quiet)
                        .padding(.horizontal, 7).frame(height: 28).background(Ink.wash, in: .capsule)
                }.buttonStyle(.plain).fixedSize().layoutPriority(2)
                .accessibilityLabel(L("查看 \(engine.materials.count) 份附件", "View \(engine.materials.count) attachments"))
                .transition(.opacity)
            }

            if engine.drawing, !hasText, !canStop, !engine.micActive {
                Button { engine.eraseDrawing() } label: {
                    Image(systemName: "eraser").font(.system(size: 16, weight: .regular))
                }
                .buttonStyle(RoundButton(size: 34)).transition(.scale(scale: 0.6).combined(with: .opacity))
                .help(L("擦掉屏幕上的画  连按两次 Esc", "Erase the drawing  Esc twice"))
                .accessibilityLabel(L("擦掉屏幕上的画", "Erase the drawing"))
            }
            if !hasText || !canStop {
                Button {
                    engine.toggleMic()
                } label: {
                    Image(systemName: engine.micActive ? "mic.fill" : "mic")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(engine.micActive ? Ink.accent : Ink.text)
                        .contentTransition(still ? .identity : .symbolEffect(.replace))
                }
                .buttonStyle(RoundButton(size: 34))
                .help(engine.micActive ? L("关闭麦克风  ⌘D", "Mute microphone  ⌘D") : L("开始语音  ⌘D", "Start voice  ⌘D"))
                .accessibilityLabel(engine.micActive ? L("关闭麦克风", "Mute microphone") : L("开始语音", "Start voice"))
            }
            if canStop {
                Halt(size: 32) { ui.halt() }
            }
            if hasText {
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 32, height: 32)
                        .background(LinearGradient(colors: [Ink.petal(1), Ink.action], startPoint: .top, endPoint: .bottom), in: .circle)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
                .buttonStyle(PressStyle())
                .help(L("执行  ↩", "Run  ↩"))
                .accessibilityLabel(L("执行指令", "Run command"))
            }
        }
        .padding(.leading, 13).padding(.trailing, 9).padding(.vertical, 8)
        .frame(minHeight: Layout.barHeight)
        .contentShape(.rect(cornerRadius: Layout.barHeight / 2))
        .onHover { hovered = $0 }
        .animation(still ? nil : .easeOut(duration: 0.12), value: revealFiles)
        .animation(still ? nil : .swift, value: canStop)
        .animation(still ? nil : .spring(response: 0.26, dampingFraction: 0.72), value: hasText)
        .animation(still ? nil : .unfurl, value: engine.drawing)
        .onAppear { typing = true }
        .onChange(of: ui.focusField) { typing = true }
        .onExitCommand(perform: escape)
    }

    private var prompt: String {
        if ui.dropping { return L("松开以添加文件", "Drop to attach") }
        if engine.hearing && !engine.transcript.isEmpty { return engine.transcript }
        if engine.question?.localValue == true {
            return engine.micActive ? L("说出要填的内容", "Say the value") : L("直接填入 · 仅本机", "Enter value · On this Mac")
        }
        if engine.micActive { return L("正在听…", "Listening…") }
        if engine.confirmation != nil || engine.consent != nil { return L("更改指令", "Change request") }
        if let question = engine.question {
            if question.localCheck { return L("确认或取消", "Confirm or cancel") }
            return question.options.isEmpty ? L("输入回答", "Type a reply") : L("回答或说出编号", "Reply or say a number")
        }
        if !engine.numbers.isEmpty { return L("说出或输入编号", "Say or type a number") }
        return engine.standing ? L("想做什么？也可以叫「扶摇」", "Ask, or say “FuYao”") : L("想做什么？", "What can I do for you?")
    }

    private func send() {
        let text = ui.draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ui.draft = ""
        ui.dismissDetail()
        let replying = engine.question != nil || engine.confirmation != nil || engine.consent != nil
        if !replying, !engine.micActive {
            if !still { ui.launch = .init(text: text.replacingOccurrences(of: "\n", with: " ")) }
            (ui.returning, ui.compact) = (true, true)
        }
        engine.submit(text)
        if still, !engine.busy, ui.returning { (ui.returning, ui.compact) = (false, false) }
    }

    private func escape() {
        if canStop || engine.micActive { ui.halt() }
        else if !engine.numbers.isEmpty { engine.clearNumbers() }
        else if ui.hasDetail { ui.dismissDetail() }
        else if !ui.draft.isEmpty { ui.draft = "" }
        else { hide() }
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(.circle)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !still ? 0.94 : 1)
            .animation(.swift, value: configuration.isPressed)
    }
}

struct Halt: View {
    var size: CGFloat = 34
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            RoundedRectangle(cornerRadius: size * 0.09, style: .continuous)
                .fill(Ink.live).frame(width: size * 0.34, height: size * 0.34)
                .frame(width: size, height: size).background(Ink.live.opacity(0.13), in: .circle)
        }
        .buttonStyle(PressStyle())
        .help(L("停止  ⌘. 或连按两次 Esc", "Stop  ⌘. or press Esc twice"))
        .accessibilityLabel(L("停止当前操作", "Stop current task"))
    }
}

struct KeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.quiet)
            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 19)
            .background(Ink.text.opacity(0.065), in: .rect(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

