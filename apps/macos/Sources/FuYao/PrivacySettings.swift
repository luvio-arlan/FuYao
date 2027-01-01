import AppKit
import AVFoundation
import FuYaoKit
import SwiftUI

struct AccessPage: View {
    let engine: TaskEngine
    let panel: PanelState
    let startSample: () -> Void
    let models: () -> Void
    @State private var ax = AX.trusted
    @State private var all = AX.everywhere
    @State private var mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var help = false

    private var complete: Bool { ax && all && mic && screen }

    var body: some View {
        Sheet(title: L("权限", "Permissions"), detail: L("按需要开启。你随时可以在系统设置里收回权限。", "Enable only what you need. You can revoke access in System Settings.")) {
            if !complete || engine.models.active == nil {
                firstTask
            }
            Block(inset: 65) {
                permission("accessibility", L("操作应用", "Control apps"),
                           AX.perApp ? L("替你点击和输入，可以只允许几个应用", "Click and type for you. Can be limited to some apps.") :
                               L("替你点击和输入", "Click and type for you"),
                           ax, partly: ax && !all) {
                    if ax { AccessGuide.openPane(Grant.control(nil).pane) }
                    else { AccessGuide.shared.begin(.control(nil)) }
                }
                permission("mic", L("麦克风", "Microphone"),
                           L("听你说话，也听你叫「扶摇」。声音不离开这台 Mac", "Hears you, and its own name. Audio stays on this Mac."), mic) {
                    AccessGuide.microphone()
                }
                permission("macwindow", L("看窗口画面", "See windows"),
                           L("看懂没有按钮信息的应用，需要时才看", "Understand apps that hide their controls, only when needed"), screen) {
                    AccessGuide.shared.begin(.screen)
                }
            }
            if !complete {
                VStack(alignment: .leading, spacing: 12) {
                    Button { withAnimation(.unfurl) { help.toggle() } } label: {
                        HStack(spacing: 7) { Text(L("开了还是不能用？", "Still not working?")); Chevron(open: help) }
                    }.buttonStyle(PillButton(kind: .quiet)).padding(.leading, -10)
                    if help {
                        Note(L("开关在系统设置的「隐私与安全性」里：操作应用是「\(Grant.control(nil).title)」，看画面是「\(Grant.screen.title)」。开关已经打开却没生效，就重新打开扶摇；还不行，把列表里旧的扶摇删掉再加一次。",
                               "Look in Privacy & Security: \(Grant.control(nil).title) for app control, \(Grant.screen.title) for window capture. If a switch is on without effect, reopen FuYao. If that fails, remove the old entry and add it again."))
                        HStack(spacing: 8) {
                            Button(L("重新打开扶摇", "Reopen FuYao")) { AccessGuide.relaunch() }.disabled(engine.busy || engine.micLive)
                            Button(L("打开系统设置", "System Settings")) { AccessGuide.openPane("Privacy") }
                            Button(L("在访达中显示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        }.buttonStyle(PillButton(kind: .soft))
                    }
                }
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .fuyaoAccessChanged)) { _ in refresh() }
    }

    private var firstTask: some View {
        let available = panel.readyForSample && engine.idle && engine.canStartSample
        return HStack(alignment: .top, spacing: 16) {
            Bloom(mood: .rest).frame(width: 42, height: 38).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(L("先试试扶摇", "Try FuYao")).font(.fyHeading).accessibilityAddTraits(.isHeader)
                Text(available ?
                     L("用自带的三份报价做一张表。全程在本机完成，无需模型或权限。",
                       "Compare three sample quotes on this Mac. No model or permissions needed.") :
                     L("回到面板，完成当前任务或保留草稿后再试。", "Finish the current task or save your draft before trying the example."))
                    .font(.fyRow).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(L("比较三份报价", "Compare quotes"), action: startSample)
                        .buttonStyle(PillButton(kind: .primary)).disabled(!available)
                    Button(engine.models.active == nil ? L("连接模型", "Connect a model") : L("模型设置", "Models"), action: models)
                        .buttonStyle(PillButton(kind: .quiet))
                }.padding(.top, 4)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Layout.inset)
        .background(Ink.tint, in: .rect(cornerRadius: Layout.groupRadius))
    }

    private func refresh() {
        (ax, all, mic, screen) = (AX.trusted, AX.everywhere, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, CGPreflightScreenCaptureAccess())
        if complete { help = false }
    }

    private func permission(_ icon: String, _ title: String, _ detail: String, _ granted: Bool,
                            partly: Bool = false, _ ask: @escaping () -> Void) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(Ink.accent)
                .frame(width: 34, height: 34).background(Ink.tint, in: .rect(cornerRadius: 10))
                .padding(.leading, Layout.inset).accessibilityHidden(true)
            Row(title: title, detail: detail) {
                if granted && !partly {
                    Label(L("已允许", "Allowed"), systemImage: "checkmark.circle.fill").font(.fyLabel).foregroundStyle(Ink.success)
                } else {
                    Button(partly ? L("部分允许", "Some apps") : L("设置…", "Set up…"), action: ask)
                        .buttonStyle(PillButton(kind: .soft))
                        .accessibilityLabel(L("设置", "Set up ") + title)
                }
            }.padding(.leading, -Layout.inset)
        }.padding(.vertical, 5)
    }
}

struct PrivacyPage: View {
    let engine: TaskEngine
    @Bindable var store: ModelStore
    @Bindable var prefs: Prefs
    @State private var hasRecords = false
    @State private var confirmClear = false
    @State private var couldNotClear = false
    @State private var couldNotRevoke = false
    private var trusted: [ModelProfile] { store.list.filter { $0.trusted && !$0.local } }
    var body: some View {
        Sheet(title: L("隐私与数据", "Privacy & Data")) {
            Block(name: L("模型访问", "Model access")) {
                SwitchRow(title: L("隐藏敏感文字", "Mask sensitive text"),
                          detail: L("发给模型前遮住电话、邮箱、证件号和密钥。可能会漏，图片里的遮不住",
                                    "Hides phone numbers, emails, IDs and keys before sending. It can miss some, and can’t mask images."),
                          value: $store.mask)
                ForEach(trusted) { p in
                    Row(title: p.displayName, detail: (p.watches == true ? L("可以发文字和窗口画面给 ", "Approved for text and window images at ") : L("可以发文字给 ", "Approved for text at ")) + p.host) {
                        Button(L("撤回授权", "Revoke")) { couldNotRevoke = !store.revoke(p.id) }.buttonStyle(PillButton(kind: .soft))
                    }
                }
            }
            Block(name: L("自定义指令", "Custom instructions")) {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $prefs.notes).font(.fyBody).lineSpacing(4).scrollContentBackground(.hidden).scrollIndicators(.never).frame(height: 84)
                        .overlay(alignment: .topLeading) {
                            if prefs.notes.isEmpty {
                                Text(L("比如：先说结论，回答短一点。", "For example: lead with the answer and keep it short."))
                                    .font(.fyBody).foregroundStyle(Ink.quiet).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }.accessibilityLabel(L("自定义指令", "Custom instructions"))
                    Text(L("每次都会告诉模型，别写密码", "Sent with every request. Leave out passwords."))
                        .font(.fyCaption).foregroundStyle(Ink.quiet).padding(.leading, 5)
                }.padding(15)
            }
            Block(name: L("本机记录", "On this Mac")) {
                SwitchRow(title: L("保留诊断记录", "Save diagnostics"),
                    detail: L("只在本机记步骤、耗时和结果，不记你说的话和文件内容",
                              "Logs steps, timing and outcomes on this Mac. Never your words or files."),
                    value: Binding(get: { prefs.saveDiagnostics }, set: {
                        engine.ledger.recording = $0
                        prefs.saveDiagnostics = $0
                        hasRecords = !engine.ledger.recordedFiles().isEmpty
                    }))
                if prefs.saveDiagnostics || hasRecords {
                    Row(title: L("诊断文件", "Diagnostic files")) {
                        Button(L("在访达中显示", "Show in Finder")) {
                            let files = engine.ledger.recordedFiles()
                            if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
                            else if let dir = engine.ledger.url?.deletingLastPathComponent() { NSWorkspace.shared.open(dir) }
                        }.buttonStyle(PillButton(kind: .soft))
                        Button(L("清除…", "Clear…")) { confirmClear = true }.buttonStyle(PillButton())
                            .confirmationDialog(L("清除这台 Mac 上扶摇的诊断记录？", "Clear FuYao’s diagnostic files on this Mac?"),
                                                isPresented: $confirmClear) {
                                Button(L("清除记录", "Clear logs"), role: .destructive) {
                                    couldNotClear = !engine.ledger.clearFiles()
                                    hasRecords = !engine.ledger.recordedFiles().isEmpty
                                }
                                Button(L("取消", "Cancel"), role: .cancel) {}
                            }
                    }
                }
            }
        }
        .onAppear { hasRecords = !engine.ledger.recordedFiles().isEmpty }
        .alert(L("本次已撤回，未能保存", "Revoked for this session only"), isPresented: $couldNotRevoke) {
            Button(L("知道了", "OK"), role: .cancel) {}
        } message: {
            Text(L("重新打开扶摇后请核对并再次撤回授权。", "Check and revoke this permission again when you reopen FuYao."))
        }
        .alert(L("无法清除诊断记录", "Couldn’t clear the diagnostic files"), isPresented: $couldNotClear) {
            Button(L("知道了", "OK"), role: .cancel) {}
        }
    }
}
