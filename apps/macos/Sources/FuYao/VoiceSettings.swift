import FuYaoKit
import SwiftUI

struct VoicePage: View {
    let engine: TaskEngine
    @Bindable var prefs: Prefs

    var body: some View {
        Sheet(title: L("语音", "Voice")) {
            Block(name: L("听写", "Dictation")) {
                Row(title: L("识别语言", "Spoken language"), detail: L("在这台 Mac 上识别，声音不上传", "Runs on this Mac. Audio is never uploaded.")) {
                    DropPick(L("识别语言", "Spoken language"), AppLanguage.allCases.map { ($0 == .system ? L("跟随界面", "Match interface") : $0.displayName, $0) },
                           pick: $prefs.dictationLanguage)
                }
                AssetRow(language: prefs.spokenLanguage).id(prefs.spokenLanguage)
                Row(title: L("说完后等多久", "Pause after speaking"),
                    detail: L("总被抢话就选「长」", "Choose Long if it cuts you off")) {
                    Segments(title: L("断句停顿", "Pause"), options: Prefs.Pause.allCases.map { ($0.title, $0) }, pick: $prefs.pause)
                }
                SwitchRow(title: L("随时待命", "Always ready"),
                          detail: L("说「扶摇」就开始听，不用点。待命时只认名字，声音不离开这台 Mac", "Say “FuYao” to start, no click needed. On standby it only listens for its name, on this Mac"),
                          value: $prefs.standby)
                Row(title: prefs.standby ? L("安静多久后回到待命", "Return to standby after") : L("安静多久后关麦", "Stop listening after silence"),
                    detail: prefs.idle == .manual ? L("连按两次 Esc 结束", "Press Esc twice to finish") : nil) {
                    DropPick(L("安静多久", "Silence"), Prefs.Idle.allCases.map { ($0.title, $0) }, pick: $prefs.idle)
                }
            }
            Block(name: L("回复", "Replies")) {
                SwitchRow(title: L("用语音回复", "Spoken replies"),
                          detail: L("你开口问，它才开口答", "It speaks only when you speak"),
                          value: $prefs.speaks)
                if prefs.speaks {
                    Row(title: L("合成声音", "AI voice"), detail: disclosure) {
                        DropPick(L("合成声音", "AI voice"), SpeechOutput.Source.allCases.map { ($0.title, $0) }, pick: $prefs.speech.source)
                    }
                    if prefs.speech.source == .local {
                        Row(title: L("本机服务地址", "Local server"), detail: L("兼容 /audio/speech，输出 WAV", "Use a /audio/speech server with WAV output")) {
                            TextField("http://127.0.0.1:8880/v1", text: $prefs.speech.base)
                                .accessibilityLabel(L("语音服务地址", "Speech endpoint")).textFieldStyle(Field()).frame(maxWidth: 234)
                        }
                        Row(title: L("模型", "Model")) {
                            TextField("kokoro", text: $prefs.speech.model)
                                .accessibilityLabel(L("语音模型", "Speech model")).textFieldStyle(Field()).frame(maxWidth: 234)
                        }
                        Row(title: L("音色", "Voice ID")) {
                            TextField("auto", text: $prefs.speech.voice)
                                .accessibilityLabel(L("音色", "Voice ID")).textFieldStyle(Field()).frame(maxWidth: 234)
                        }
                        if !prefs.speech.acceptsLocalEndpoint {
                            Text(L("请使用本机地址，并填好模型和音色。", "Enter a loopback URL, model and voice ID."))
                                .font(.fyLabel).foregroundStyle(Ink.danger).padding(12)
                        }
                    }
                    if prefs.speech.source != .realtime {
                        Row(title: L("语速", "Speed")) {
                            Dial(title: L("语速", "Speed"), value: $prefs.speech.speed, range: 0.7...1.5, step: 0.1).frame(width: 156)
                            Text(String(format: "%.1f×", prefs.speech.speed)).font(.fyLabel.monospacedDigit()).frame(width: 39)
                        }
                    }
                    if engine.voiceFallback && prefs.speech.source != .system {
                        Text(L("上次合成未成功，已用系统声音朗读。", "The last request fell back to the Mac voice."))
                            .font(.fyLabel).foregroundStyle(Ink.mark).padding(12)
                    }
                }
            }
        }
        .onChange(of: prefs.dictationLanguage) { engine.relisten() }
        .onChange(of: prefs.pause) { engine.relisten() }
        .onChange(of: prefs.standby) { _, on in
            if on { engine.standByIfAllowed() } else if engine.standing { engine.muteMic() }
        }
        .onChange(of: prefs.idle) { engine.keepMic() }
        .onChange(of: prefs.speech) { engine.silence() }
        .onChange(of: prefs.speaks) { engine.silence() }
    }

    private var disclosure: String {
        switch prefs.speech.source {
        case .system: L("随回答语言自动选择", "Matches the answer’s language")
        case .local: L("将简短回复交给本机服务。朗读选区始终使用系统声音。",
                       "Short replies go to the local server. Selected text uses the Mac voice.")
        case .realtime: L("仅将 OpenAI API 的简短回复送到该服务合成，另计 API 费用。其他内容使用系统声音。",
                          "Resends short OpenAI API replies to OpenAI for speech at extra API cost. Everything else uses the Mac voice.")
        }
    }
}

private struct AssetRow: View {
    let language: AppLanguage
    @State private var status: SpeechAssets.Status?
    @State private var installing = false
    @State private var message: String?

    var body: some View {
        Group {
            if let status, status != .available {
                Row(title: L("离线识别", "On-device speech"),
                    detail: message ?? (status == .missing
                        ? L("请先下载识别语言。", "Download this language to use voice input.")
                        : L("此语言暂不支持。", "This language isn’t supported."))) {
                    if installing { ProgressView().controlSize(.small) }
                    else if status == .missing {
                        Button(L("下载", "Download")) { installing = true }.buttonStyle(PillButton(kind: .soft))
                    }
                }
            }
        }
        .task(id: installing) {
            if installing {
                defer { if !Task.isCancelled { installing = false } }
                do {
                    try await SpeechAssets.install(for: language)
                    message = nil
                } catch { if !Task.isCancelled { message = error.localizedDescription } }
            }
            let updated = await SpeechAssets.status(for: language)
            guard !Task.isCancelled else { return }
            status = updated
        }
    }
}
