<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Brand/FuYao-Wordmark-White.svg">
  <img src="Brand/FuYao-Wordmark.svg" width="240" alt="FuYao 扶摇">
</picture>

# 扶摇 · 可以随时接手的 Mac 助手

让扶摇整理文件、比较报价、操作应用。你可以中途改口，或者按两次 Esc 叫停。它会用原文、窗口状态或文件回读核对结果。已发出的动作可能已经生效。

**0.7.0 预览 · Apple 芯片 · macOS 26 及以上**　[研发进度](Docs/STATUS.md)　[架构与研究计划](Docs/FUYAO.md)　[工程手册](Docs/ENGINEERING.md)

## 第一次用

1. 在菜单栏点扶摇的五瓣图标，打开「设置」。在「权限」里按需允许「操作应用」和「看窗口画面」。想说话时再开「麦克风」。
2. 在「模型」选择服务商，输入自己的 API 密钥，核对可用模型，点「连接」。本机兼容服务在「更多服务」中配置。密钥保存在 Mac 钥匙串。预览包没有内置模型权重。
3. 按 **⌥ 空格** 唤起。先不选文件，输入「把这三份供应商报价放到一张表里，按单价排」。出现文件提示后点「试用示例」。也可以直接把三份报价副本拖进输入框。

<picture>
  <img src="Docs/evidence/03-change.png" width="650" alt="Mac 面板示例，修改报价比较条件后查看结果">
</picture>

[输入](Docs/evidence/01-entry.png)　[比较报价](Docs/evidence/02-price.png)　[核对原文](Docs/evidence/04-evidence.png)　·　以上为 0.6.1 界面记录。

**试用范围**　请使用练习页面和文件副本。未知网页可能在保存时同时提交。云端服务可能收到任务内容或窗口信息，避免用敏感材料。双 Esc 可以阻止后续操作，无法收回已有的副作用。「通用 → 我一动手就停下」可开启鼠标接管。剪辑、动态落点和多路协作仍在实验中。

## 核心代码

| 层 | 负责什么 |
| --- | --- |
| [SwiftUI 与 AppKit](apps/macos/Sources/FuYao) | 菜单栏、输入、语音反馈、指引与接管 |
| [Swift 宿主](apps/macos/Sources/FuYaoKit) | 读取控件，绑定真实窗口，派发动作，回读结果 |
| [Rust 核心](Core/crates) | 提取约束、核对对象身份与执行许可、解析模型响应、处理文件 |
| [剪辑实验](apps/macos/Sources/EditCore) | 从画面选片、保留已锁片段和处理修订。独立编译，不操作桌面 |
| [实验与验收](scripts) | 按独立终态核对成功、误操作、改口、停止和时延 |

从 [AGENTS.md](AGENTS.md) 和 [Docs/STATUS.md](Docs/STATUS.md) 接手。Mac 运行 `./scripts/verify.sh`。Linux 首次运行 `bash scripts/cloud.sh setup`，之后用 `bash scripts/cloud.sh test`。构建与分发见[工程手册](Docs/ENGINEERING.md#构建和安装)。

在 Mac 上双击 [scripts/sync_main.command](scripts/sync_main.command) 可从 GitHub 拉取最新源码。只做快进，有本地改动时保留原目录，使用旁边的干净副本。[核对版本与路径](Docs/ENGINEERING.md#同步源码)

代码使用 [Apache-2.0](LICENSE)。品牌、第三方资源与模型许可见 [NOTICE](NOTICE)。
