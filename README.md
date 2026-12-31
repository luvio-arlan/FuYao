<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Brand/FuYao-Wordmark-Ivory.svg">
  <img src="Brand/FuYao-Wordmark-Ink.svg" width="245" alt="FuYao 扶摇">
</picture>

# 一语风起，扶摇万里

**FuYao 扶摇是一款 AI 原生桌面智能体。** 你用语音或文字说出想做的事，扶摇在当前桌面上操作应用。你能看到进度，随时改口或叫停。

第一站是 Mac，下一站是 Windows。以 OpenAI Skydive 为体验参照，重点考察从开口到首次有效动作要多久、操作是否容易看懂、用户能否及时接管。

## 一个能说明扶摇的场景

> “把这三份供应商报价放到一张表里，按单价排。”
>
> “等等，按含税到手价比，运费没写的标出来。”

扶摇应保留已经核对的型号，调整比较口径，标出缺失信息。你能从表格回到对应报价原文。即使在中途改主意，也不用重新交代任务。

这是产品设计的验收场景，尚未作为已上线能力发布。

## 项目约定

| 主题 | 当前方向 |
| --- | --- |
| 产品 | 语音和文字共享同一任务。操作可见、可打断，关键动作可确认 |
| 平台 | macOS 首发，Windows 共用任务语义，原生交互分别设计 |
| 工程 | Rust 共享核心，Mac 用 Swift、AppKit 与 SwiftUI，Windows 规划采用 WinUI 3 |
| 品牌 | 两笔 F、墨黑与绢白、朱日点色。中文名「扶摇」，英文名「FuYao」 |
| 阶段 | 定位与设计。架构是目标方案，性能数字是验收目标，均不代表已完成的实现 |

## 阅读顺序

1. [产品定位](Docs/PRODUCT.md) — 为谁解决什么问题，首发优先做什么，怎样验收。
2. [技术路线](Docs/ARCHITECTURE.md) — 语言分工、平台边界、兼容策略和性能预算。
3. [品牌设计](Brand/BRAND.md) — 标志、字标、配色、文案和海报源文件。

[查看墨黑主海报](Brand/FuYao-Poster-Ink.png)
