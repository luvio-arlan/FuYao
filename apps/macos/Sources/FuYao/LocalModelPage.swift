import AppKit
import FuYaoKit
import SwiftUI
import UniformTypeIdentifiers

struct LocalModelPage: View {
    let store: ModelStore
    let pack: OnDevicePack
    let back: () -> Void
    @State private var removing = false
    private var active: Bool { store.active?.onDevice == true }

    private var state: String {
        switch pack.stage {
        case .downloading(let f): L("正在下载 \(Int(f * 100))%", "Downloading \(Int(f * 100))%")
        case .copying: L("正在导入", "Importing")
        case .checking: L("正在校验文件", "Verifying the file")
        default: pack.installed ? L("已安装，不需要账号和密钥", "Installed. No account or key needed.") : L("下载 3 GB 后就能用，不需要账号和密钥", "A 3 GB download. No account or key needed.")
        }
    }

    var body: some View {
        DetailSheet(parent: L("模型", "Models"), icon: "qwen", title: ModelProfile.native.name, detail: state, back: back) {
            if pack.isBusy { Button(L("取消", "Cancel")) { pack.cancel() }.buttonStyle(PillButton(kind: .soft)) }
            else if active { InUse() }
            else if pack.installed, !failed { Button(L("使用", "Use")) { pack.use(in: store) }.buttonStyle(PillButton(kind: .primary)) }
            else { Button(L("下载", "Download")) { pack.install(into: store) }.buttonStyle(PillButton(kind: .primary)) }
        } content: {
            if case .downloading(let fraction) = pack.stage { Meter(value: fraction) }
            if case .failed(let text) = pack.stage { Text(text).font(.fyLabel).foregroundStyle(Ink.mark).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4) }
            Block {
                Row(title: L("适合做什么", "Good for"), detail: L("日常问答、指引和填表。难的任务换更大的模型。", "Questions, guidance and forms. Switch to a larger model for harder tasks.")) { EmptyView() }
                Row(title: L("隐私", "Privacy"), detail: L("推理全在这台 Mac 上，内容不外发。", "Everything runs on this Mac. Nothing is sent out.")) { EmptyView() }
                Row(title: L("内存", "Memory"), detail: L("第一次用要等几秒，闲两分钟后自动释放。", "First use takes a few seconds. Memory is freed after two idle minutes.")) { EmptyView() }
                if !pack.installed, !pack.isBusy {
                    Row(title: L("已经下载过？", "Already have it?"), detail: pack.fileName) {
                        Button(L("导入…", "Import…"), action: choose).buttonStyle(PillButton(kind: .soft))
                    }
                }
                Row(title: L("来源与许可", "Source and license")) {
                    Link(destination: pack.info) { HStack(spacing: 5) { Text(L("查看", "View")); Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)) } }
                        .font(.fyLabel).foregroundStyle(Ink.accent)
                }
            }
            if pack.installed && !pack.isBusy {
                Button(L("移除模型…", "Remove model…")) { removing = true }.buttonStyle(PillButton(kind: .quiet)).padding(.leading, -10)
            }
        }
        .confirmationDialog(L("将扶摇下载或导入的模型移到废纸篓？", "Move FuYao’s model copy to the Trash?"), isPresented: $removing) {
            Button(L("移到废纸篓", "Move to Trash"), role: .destructive) { pack.remove(from: store) }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var failed: Bool { if case .failed = pack.stage { true } else { false } }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.message = L("选择 \(pack.fileName)。扶摇会核对文件并保留原件。", "Select \(pack.fileName). FuYao verifies a copy and keeps the original.")
        panel.prompt = L("导入并使用", "Import and use")
        panel.begin { response in
            if response == .OK, let file = panel.url { pack.install(from: file, into: store) }
        }
    }
}

/// 一条会平滑长长的进度。
struct Meter: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.text.opacity(0.08))
                Capsule().fill(Ink.action)
                    .frame(width: max(6, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 6).animation(.easeOut(duration: 0.4), value: value)
        .accessibilityRepresentation { ProgressView(value: value) }
    }
}
