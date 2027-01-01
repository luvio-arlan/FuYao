import Foundation

/// Recover a short stop request, or a known whole-utterance transcription
/// of a local readout. Never correct text into approval, copy or an edit.
enum VoiceInput {
    static func command(_ text: String) -> String {
        let phrase = text.filter { !$0.isWhitespace && !"，。！？,.!?".contains($0) }
        if ["听一下", "听一停", "停一听", "先听一下", "先停一下", "停下吧", "先停一下吧"].contains(phrase) {
            return "停止"
        }
        // The Mandarin recognizer can transcribe 朗读 as 朗都. Only
        // this whole phrase is accepted. Never substitute inside dictated
        // text or a question, and never route the result to a provider.
        if text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "。.!！"))) == "朗都回答" {
            return "朗读回答"
        }
        return text
    }

    /// A deliberately tiny vocabulary for audio overlapping narration.
    /// No text from this path is ever submitted as a command.
    static func interrupt(_ text: String) -> Bool {
        let t = command(text).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch t {
        case "停", "停止", "停下", "停一下", "停一停", "别说了", "先停", "取消", "暂停",
             "stop", "stop now", "please stop", "cancel", "pause", "stop talking": return true
        default: return false
        }
    }

    static func terms(_ language: AppLanguage) -> [String] {
        if language.english {
            return ["FuYao", "Stop", "Stop now", "Cancel", "Show fields", "Show numbers", "Send button",
                    "Next field", "Read numbers", "Hide numbers", "Click number", "Undo that", "Search the web", "Match rows by ID",
                    "Open the copy", "Show details", "Show unmatched rows", "Next edits",
                    "Use selected files", "Attach files", "List attachments", "Undo that fill",
                    "Read the answer", "Continue reading", "Copy the answer", "Use the local model",
                    "Set name to", "Set city to", "Fill in", "Do not submit", "Don’t send", "Show fields instead"]
        }
        return ["扶摇", "停", "停一下", "取消", "撤销", "显示输入框", "显示编号", "下一栏", "发送按钮",
                "读出编号", "继续读编号", "朗读回答", "把回答读出来", "继续读", "复制回答", "使用本机模型", "隐藏编号", "点击", "按编号填表", "打开副本", "查看明细", "撤销这次填写", "查看未匹配", "下一页明细", "查一下", "退出", "按单价排", "按含税到手价排",
                "填入", "姓名填入", "城市填入", "填写姓名", "先不要提交", "不要发送", "改成显示输入框", "使用选中的文件", "添加文件", "查看附件", "移除最后一个附件", "运费没写的标出来", "供应商报价", "会议记录里的待办", "按负责人分组", "按截止日期排", "换成"]
    }
}
