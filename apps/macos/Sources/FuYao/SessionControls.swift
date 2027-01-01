import AppKit
import FuYaoKit
import SwiftUI

/// The overlay has no conversation history of its own. These controls project
/// one live turn, leaving the target application as the working surface.
/// This target stays in the same place when a live transcript becomes longer.
struct ListeningHead: View {
    let engine: TaskEngine
    let ui: PanelState
    let showCaption: Bool
    let limit: CGFloat
    var brief: CompactReply? = nil

    var body: some View {
        VStack(spacing: -2) {
            Button(action: ui.expand) {
                VoiceMark(engine: engine)
                    .frame(width: 64, height: 64)
                    .contentShape(.circle)
            }
            .buttonStyle(PressStyle()).zIndex(1)
            .help(L("改用键盘", "Type instead"))
            .accessibilityLabel(L("改用键盘", "Continue with keyboard"))
            if let answer = brief {
                answer.withStop(ui.halt)
            } else {
                SessionCaption(engine: engine, ui: ui, compact: true, listening: true, showCaption: showCaption, limit: limit)
            }
        }
    }
}

private struct VoiceMark: View {
    let engine: TaskEngine
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // Meter updates should only invalidate the mark itself.
        let level: Float = still ? 0 : engine.level
        return ZStack {
            VoiceAura(level: level, speaking: engine.speaking)
            Bloom(mood: .hearing(level), voice: true)
                .frame(width: 27, height: 23).offset(x: 0.4, y: 0.4)
        }
        .accessibilityHidden(true)
    }
}

struct RestingMark: View {
    let engine: TaskEngine
    let ui: PanelState
    @State private var over = false

    var body: some View {
        Button(action: ui.expand) {
            Bloom(mood: ui.unfurled ? .rest : .folded)
                .frame(width: 23, height: 20)
                .frame(width: 40, height: 40)
                .glass(20, milk: 0.8, lift: 0.56)
                .overlay(alignment: .bottomTrailing) {
                    if engine.standing { Circle().fill(Ink.accent).frame(width: 7, height: 7).padding(5).transition(.scale) }
                }
                .opacity(over || engine.standing ? 1 : 0.78)
                .onHover { over = $0 }
        }
        .buttonStyle(PressStyle())
        .help((engine.standing ? L("说「扶摇」就能叫它", "Say “FuYao” to start") : L("展开扶摇", "Expand FuYao")) + "  " + Prefs.shared.summon.title)
        .accessibilityLabel(engine.standing ? L("展开扶摇，麦克风待命中", "Expand FuYao, microphone on standby") : L("展开扶摇", "Expand FuYao"))
    }
}

struct SessionCaption: View {
    let engine: TaskEngine
    let ui: PanelState
    let compact: Bool
    var listening = false
    var showCaption = true
    let limit: CGFloat
    @State private var aiming: CGFloat?
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still

    private var running: Bool { engine.busy || engine.hearing || !showCaption }
    private var file: URL? { running ? nil : engine.delivery }
    private var undo: String? {
        guard !running else { return nil }
        return engine.notice?.undo ?? engine.undoStep
    }
    private var title: String {
        if !running, let r = engine.remark { return r.text }
        if large { return L("正在听", "Listening") }
        return engine.liveCaption
    }
    /// 说的话已经用大字写在屏幕中间了，这里不再重复一遍。
    private var large: Bool {
        engine.hearing && !engine.transcript.isEmpty && Prefs.shared.center && engine.question?.localValue != true && engine.interaction != .form
    }
    private var detail: Bool { file != nil && (engine.sheetReceipt != nil || engine.result != .none) }
    private var stop: Bool { compact && (engine.busy || listening) }

    /// Live dictation gets one column for the whole utterance. Avoid
    /// remeasuring every hypothesis and moving the stop button every syllable.
    private func width(for line: String) -> CGFloat {
        let available = min(Layout.barWidth, limit)
        let buttons: CGFloat = (file == nil ? 0 : 72) + (detail ? 15 : 0)
            + (undo != nil ? 34 : 0) + (stop ? 33 : 0)
        let margin: CGFloat = (stop || undo != nil ? 19 : 28) + (!running && engine.remark?.loud == true ? 22 : 0)
        let space = max(40, available - margin - buttons)
        if stop, let aiming { return min(aiming, space) }
        if engine.hearing && !engine.transcript.isEmpty && !large { return min(space, 234) }
        let width = (line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
        return min(space, 292, ceil(width) + 2)
    }

    var body: some View {
        let line = title
        let lineWidth = width(for: line)
        let visible = engine.hearing ? DictationCaption.visible(line, width: lineWidth) : line
        return HStack(spacing: 6) {
            Button {
                if detail { ui.showResult = true }
                else if !running && engine.remark?.loud == true && !engine.current.isEmpty { ui.showLedger = true }
                ui.expand()
            } label: {
                HStack(spacing: 6) {
                    if !running, engine.remark?.loud == true {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Ink.mark)
                    } else if file != nil {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.success)
                    }
                    if file != nil, let caption = engine.reportCaption, let note = caption.detail,
                       line == [caption.primary, note].joined(separator: " · ") {
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: line).font(.fyLabel).lineLimit(1).fixedSize()
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: caption.primary).font(.fyLabel).lineLimit(1).minimumScaleFactor(0.89)
                                Text(verbatim: note).font(.fyCaption).foregroundStyle(Ink.quiet).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: lineWidth, alignment: .leading)
                    } else {
                        Text(verbatim: visible)
                        .font(.fyLabel)
                        .lineLimit(running ? 1 : 2)
                        .truncationMode(engine.hearing ? .head : .tail)
                        .frame(width: lineWidth, alignment: stop ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(still || engine.hearing ? .identity : .opacity)
                    }
                    if detail {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.quiet)
                    }
                }
                .padding(.vertical, 4).frame(minHeight: 28).contentShape(.rect)
            }.buttonStyle(.plain)
            .help(file.map { L("已保存 \($0.lastPathComponent)，查看明细", "Saved \($0.lastPathComponent). View details.") } ?? line)
            .accessibilityLabel(file.map { L("\(line)。已保存 \($0.lastPathComponent)", "\(line). Saved \($0.lastPathComponent)") } ?? line)
            .accessibilityHint(detail ? L("查看明细", "View details") : L("展开输入栏", "Open input bar"))
            .accessibilityActions {
                if engine.guideProgress != nil {
                    Button(L("下一步指引", "Next hint")) { engine.moveInGuide(.walkNext) }
                    Button(L("上一步指引", "Previous hint")) { engine.moveInGuide(.walkBack) }
                    Button(L("再说一遍", "Repeat hint")) { engine.moveInGuide(.walkRepeat) }
                    Button(L("结束指引", "End guidance")) { engine.moveInGuide(.walkEnd) }
                }
                ForEach(engine.numbers) { marker in
                    Button(L("\(marker.id) 号，\(marker.title)", "\(marker.id), \(marker.title)")) {
                        engine.chooseMarker(marker)
                    }
                }
            }
            if let file {
                Button(L("打开", "Open")) { engine.openDelivery() }
                    .buttonStyle(.plain).font(.fyLabel).foregroundStyle(Ink.accent).fixedSize()
                    .help(file.path).padding(.horizontal, 4)
            }
            if let undo {
                Button {
                    if engine.offersFormUndo { engine.undoForm() }
                    else { engine.undo(undo) }
                } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(RoundButton(size: 28))
                .accessibilityLabel(engine.offersFormUndo ? L("撤销表单填写", "Undo form fill") : L("撤销", "Undo"))
                .help(engine.offersFormUndo ? L("撤销表单填写", "Undo form fill") : L("撤销", "Undo"))
            }
            if stop { Halt(size: 27, tap: ui.halt) }
        }
        .padding(.leading, 14)
        .padding(.trailing, undo != nil || stop ? 5 : 14)
        .padding(.vertical, 4)
        .glass(18, milk: 0.86, lift: 0.57)
        .overlay {
            if engine.busy && !engine.hearing && !still && !solid && contrast != .increased {
                ActivityEdge().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onHover { inside in aiming = inside && stop ? lineWidth : nil }
        .onChange(of: stop) { _, active in if !active { aiming = nil } }
        .animation(still || aiming != nil ? nil : .swift, value: running)
    }
}

struct ReplyView: View {
    let engine: TaskEngine
    let ui: PanelState
    private var showSources: Bool { engine.sourceView != .collapsed }

    var body: some View {
        let list = engine.webResults
        if showSources, !list.isEmpty, engine.answer != nil {
            Button { engine.displaySources(.collapsed) } label: {
                Label(L("返回回答", "Back to answer"), systemImage: "chevron.left")
            }.buttonStyle(.plain).font(.fyLabel).foregroundStyle(Ink.quiet)
        } else if engine.answer != nil {
            HStack(alignment: .top, spacing: 7) {
                SayingView(engine: engine).frame(maxWidth: .infinity, alignment: .leading)
                if list.isEmpty {
                    CopyAnswer(engine: engine)
                        .padding(.top, -4).padding(.trailing, -6)
                        .disabled(engine.busy).opacity(engine.busy ? 0 : 1).accessibilityHidden(engine.busy)
                }
            }
        }
        if !list.isEmpty && engine.busy && engine.answer == nil {
            Text(L("正在核对 \(list.count) 条来源…", "Checking \(list.count) sources…"))
                .font(.fyLabel).foregroundStyle(Ink.quiet)
        } else if !list.isEmpty && (engine.answer == nil || showSources) {
            SearchSources(engine: engine)
        }
        if !list.isEmpty, !showSources, let a = engine.answer, !a.text.isEmpty, engine.phase == .idle {
            HStack(spacing: 8) {
                Button { engine.displaySources(.list) } label: {
                    HStack(spacing: 5) {
                        Text(L("\(list.count) 条来源", list.count == 1 ? "1 source" : "\(list.count) sources"))
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                }.buttonStyle(.plain).font(.fyLabel)
                Spacer()
                CopyAnswer(engine: engine).id(engine.turn)
            }.foregroundStyle(Ink.quiet)
        }
    }
}
