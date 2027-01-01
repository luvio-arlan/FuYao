import AppKit
import FuYaoKit
import SwiftUI

struct GeneralPage: View {
    let engine: TaskEngine
    @Bindable var prefs: Prefs
    let recenter: () -> Void

    var body: some View {
        Sheet(title: L("通用", "General")) {
            Block(name: L("面板", "Panel")) {
                Row(title: L("界面语言", "Language")) {
                    DropPick(L("界面语言", "Language"), AppLanguage.allCases.map { ($0.displayName, $0) }, pick: $prefs.language)
                }
                Row(title: L("唤起与叫停", "Show or stop FuYao")) {
                    DropPick(L("快捷键", "Shortcut"), Prefs.Summon.allCases.map { ($0.title, $0) }, pick: $prefs.summon)
                }
                SwitchRow(title: L("把话写在屏幕上", "Write on the screen"),
                          detail: L("你说的话和简短的回答用大字写在屏幕中间，读完飞回面板", "Your words and short replies appear in large type, then return to the panel"), value: $prefs.center)
                SwitchRow(title: L("自动收起面板", "Minimize automatically"),
                          detail: L("切回其他应用或开始操作时，只保留一小条", "Keep just the status pill when you switch apps or a task starts"), value: $prefs.tuck)
                Row(title: L("面板位置", "Panel position"),
                    detail: L("拖动面板的空白处即可移动", "Drag an empty part of the panel to move it")) {
                    Button(L("回到顶部居中", "Reset position"), action: recenter).buttonStyle(PillButton(kind: .soft))
                }
            }
            Block(name: L("操作电脑", "Computer control")) {
                Row(title: L("动作速度", "Pace"), detail: paceDetail) {
                    Segments(title: L("动作速度", "Pace"), options: Pace.allCases.map { ($0.title, $0) }, pick: $prefs.pace)
                }
                SwitchRow(title: L("显示扶摇的指针", "Show FuYao’s pointer"), value: $prefs.pointer)
                SwitchRow(title: L("我一动手就停下", "Stop when I take over"),
                          detail: L("关着时你和扶摇可以同时用电脑，连按两次 Esc 随时叫停", "When off, you and FuYao can work side by side. Press Esc twice to stop."), value: $prefs.userTakeover)
            }
            .onChange(of: prefs.pace) { demonstrate() }
            .onChange(of: prefs.pointer) { _, on in if on { demonstrate() } }
        }
    }

    private var paceDetail: String {
        switch prefs.pace {
        case .calm: L("放慢移动，方便跟上每一步", "Follow each movement at a slower pace")
        case .even: L("可撤销的输入可与指针同步进行，其他动作最多等 0.3 秒", "Type reversible edits while the pointer moves. Other actions wait up to 0.3 seconds.")
        case .fast: L("操作时不等指针", "Act without waiting for the pointer")
        }
    }

    private func demonstrate() {
        guard !engine.busy, prefs.pointer, let h = NSScreen.screens.first?.frame.height else { return }
        let m = NSEvent.mouseLocation
        _ = engine.actuator.onCue?(.init(kind: .press, rect: CGRect(x: m.x - 27, y: h - m.y - 14, width: 54, height: 28), title: prefs.pace.title))
    }
}

struct ShortcutsPage: View {
    @Bindable var prefs: Prefs
    private var keys: [(String, String)] { [
        (L("说话", "Voice"), "⌘D"), (L("发送", "Send"), "↩"), (L("换行", "New line"), "⇧↩"), (L("新对话", "New conversation"), "⌘N"),
        (L("添加文件", "Attach files"), "⌘O"), (L("收起面板", "Minimize"), "⌘M"), (L("停下来", "Stop"), "⌘."), (L("设置", "Settings"), "⌘,"),
    ] }
    private var lines: [String] { [
        L("把窗口缩小一点，放到左边", "Make this window smaller, on the left"), L("放一首周杰伦的歌", "Play a Jay Chou song"),
        L("给文件传输助手写一句话，先别发", "Draft a message, don’t send it yet"), L("这个按钮是做什么的", "What does this button do"),
        L("等等，换成另一个", "Wait, use the other one"), L("在屏幕上画一个爱心", "Draw a heart on the screen"),
        L("用我选中的文件", "Use the files I selected"), L("按学号把表填好", "Match rows by ID"),
    ] }

    var body: some View {
        Sheet(title: L("快捷键", "Shortcuts")) {
            Block(name: L("在任何应用里", "In any app")) {
                Row(title: L("打开或收起扶摇", "Show or hide FuYao")) { KeyCap(prefs.summon.title) }
                Row(title: L("停下来", "Stop"), detail: L("一秒内按两下。没在忙时会擦掉屏幕上的画。", "Press twice within a second. When idle, it erases the drawing.")) { KeyCap("Esc  Esc") }
            }
            VStack(alignment: .leading, spacing: 9) {
                Heading(L("在面板里", "In the panel"))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)], spacing: 0) {
                    ForEach(keys, id: \.0) { name, key in
                        HStack { Text(name).font(.fyRow); Spacer(); KeyCap(key) }.padding(.horizontal, Layout.inset).frame(height: 38)
                            .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 5).background(Ink.group, in: .rect(cornerRadius: Layout.groupRadius, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 9) {
                Heading(L("试着这样说", "Try saying"))
                Wrap(spacing: 8) {
                    ForEach(lines, id: \.self) { Text($0).font(.system(size: 13)).padding(.horizontal, 14).frame(height: 32).background(Ink.group, in: .capsule) }
                }
            }
        }
    }
}

/// 一行放不下就换行。
struct Wrap: SwiftUI.Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize { lay(proposal.width ?? .infinity, subviews).1 }
    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (v, p) in zip(subviews, lay(bounds.width, subviews).0) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func lay(_ width: CGFloat, _ views: Subviews) -> ([CGPoint], CGSize) {
        var at = CGPoint.zero, row: CGFloat = 0, out: [CGPoint] = [], widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if at.x > 0, at.x + s.width > width { at = CGPoint(x: 0, y: at.y + row + spacing); row = 0 }
            out.append(at)
            at.x += s.width + spacing
            (row, widest) = (max(row, s.height), max(widest, at.x - spacing))
        }
        return (out, CGSize(width: widest, height: at.y + row))
    }
}

struct HabitsPage: View {
    let engine: TaskEngine
    @State private var pending: String?
    var body: some View {
        Sheet(title: L("常用操作", "Workflows")) {
            if engine.habits.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 32)).foregroundStyle(Ink.quiet)
                        .accessibilityHidden(true).padding(.bottom, 3)
                    Text(L("还没有常用操作", "No saved workflows")).font(.fyHeading)
                    Text(L("扶摇做成过的事会记在这台 Mac 上，下次直接做，更快。", "FuYao remembers what worked on this Mac and repeats it faster."))
                        .font(.fyBody).foregroundStyle(Ink.quiet).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.top, 90)
            } else {
                Block {
                    ForEach(engine.habits) { h in
                        Row(title: h.example, detail: L("\(h.steps) 步 · 已复用 \(h.wins) 次", "\(h.steps) steps · Reused \(h.wins) times")) {
                            Button(L("移除", "Remove")) { pending = h.id }.buttonStyle(PillButton())
                        }
                    }
                }
            }
        }
        .confirmationDialog(L("移除这项常用操作？", "Remove this workflow?"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button(L("移除", "Remove"), role: .destructive) { if let id = pending { engine.forget(id) } }
            Button(L("取消", "Cancel"), role: .cancel) { pending = nil }
        }
    }
}
