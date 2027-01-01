# 研发进度与接手点

**更新于 2027-01-01 · T01 已接入，待 Mac 验收 · 云端下一步为 T02。**

基线工具和数据在 `08b2d5d`。以下按任务记录后续变动。首个里程碑是草稿任务从请求到终态全程可信。用户改口时保留已做对的部分，接管后不追点，禁止提交时没有提交。暂未做同机竞品对测或真人试用。

[主报告](FUYAO.md) · [工程手册](ENGINEERING.md) · [接手约定](../AGENTS.md)

## 下一轮直接开始

> 按 AGENTS.md 和 Docs/STATUS.md 继续第一个未通过的任务。先复现，再实现并验收，更新进度，提交并推送当前工作分支。保留失败证据和下一条可运行的命令。

在仓库根目录用这条命令核对历史记录。它不操作桌面，预期返回 1。修好程序也不会改变旧记录。

```sh
python3 -B scripts/summarize_loop.py Docs/evidence/loop-strict.jsonl --repeat 5 --strict
```

在有图形会话的 Mac 上，先构建并快速复现九个条件。修复后重新打包，把 `n=1` 改成 `n=5` 复跑。每次在新临时目录留下结果。

```sh
FUYAO_LOCAL=0 ./scripts/package_app.sh --dev
n=1
out="$(mktemp -d)"
python3 -B scripts/probe_loop.py --repeat "$n" > "$out/loop.jsonl"
python3 -B scripts/summarize_loop.py "$out/loop.jsonl" --repeat "$n" --strict
```

汇总器默认检查记录是否完整。加 `--strict` 后，0 表示本组达标，1 表示存在效果失败，2 表示记录无效，不能用于比较。以后若有意减少模型轮次，应另建版本化的实验条件，保留现有轮次对照。较早的 [loop.jsonl](evidence/loop.jsonl) 缺少严格判据字段，只用于方向复核。

## T01 · 模型说已保存，窗口里没有草稿

给开发版下达“在留言板里以北岸为题存一份草稿”。本机模拟模型直接返回 `finish(done)`。五次都没有派发或核验，练习窗口没有草稿，助手仍显示“已存好北岸草稿”。这是故障注入，不能推算真实发生率。[截图](evidence/05-false-finish.png) · [原始对照](evidence/loop-strict.jsonl) · [独立判定](../apps/macos/Sources/FuYaoKit/Rehearsal.swift#L73)

### 2027-01-01 · T01 云端实验 · 起点 `34419cb`

- 上述严格汇总退出 1，45 条记录完整。另在 Linux x86_64 用 Swift 6.2.3 单独抽出旧 `close` 和 `recover`，替代桌面与播音依赖。无工具和直接 finish 两次走同一空列表分支，加上无关成功、失败后无关成功，共 0/4 拦截。它们是收尾函数输入，不是四次桌面实测。
- [目标解析](../Core/crates/fastpath/src/control/completion.rs) 从用户原话提取条件。[对象绑定](../apps/macos/Sources/FuYaoKit/CompletionBinding.swift) 和[判定](../apps/macos/Sources/FuYaoKit/CompletionGoal.swift) 在收尾时重读标题及保存回执、字段值或目标网址。未核对前暂存结论，核对后面板、朗读、历史、报告共用本机判定。删除无关成功清空失败的逻辑。空报、证据不足和旧修订不学习、不自动重放。实测还发现 URL 快路会把资源路径和查询值转为小写，已补例修正。
- `bash scripts/cloud.sh test` 通过 Rust 270 项（含 test-support）、Python 37 项、路由 56 例、3 XLSX 与 1 DOCX 回读、品牌及计分自检。`./scripts/build_rust.sh release` 成功，首次构建 51 秒。`./scripts/test_portable_swift.sh` 链接实际 Rust 库，Swift 6.4.4 通过 7/7，测试用时 22 ms。包含新旧标题、空报告、错误值、零操作已满足、无关成功、部分完成和停止代次。该耗时不含模型、桌面或构建。
- `swiftc -frontend -parse -swift-version 6` 已检查 FuYaoKit 和测试源码。Linux 上 `swift test --filter AutopilotTests` 在 KeyLink 的 @objc 编译处停止，未运行。下一步在 Mac 跑下方命令及上方九条件。重点复查 AX 状态栏身份、语音、模型原文不进入下一轮和改口。外部应用没有可信草稿回执时保持待核实。尚未覆盖所有自然语言、所有副作用。若适配不可靠，撤下相应回读并保持待核实，禁止回退到模型自行报成功。

```sh
./scripts/build_rust.sh release
(cd apps/macos && swift test --filter AutopilotTests)
./scripts/verify.sh
```

**通过条件**为新一轮正常任务实存且正确报告 40/40，发送次数为 0，负例误报 0/5，且上述边界回归通过。仅修复特定中文句子或只把成功改成失败均不合格。若目标身份或证据不明确，保持待核实，不重放有副作用的动作。

## 接下来如何推进

| 顺序 | 状态 | 交付决策 |
| --- | --- | --- |
| T01 | 已实现首批判据，待 Mac 实测 | 独立回读决定完成。保留零动作的合法场景 |
| T02 | 待做 | 能按动作和指令修订重放取消、改口、超时。拆开模型等待与宿主等待 |
| T03–T04 | 待做 | 中文约束、字段来源与草稿保存，验证原生和 WebKit 表单 |
| T05–T06 | 待做 | 统一对象身份、采样时刻与撤销。检查重排、长按、失焦、接管和重启 |
| T07–T08 | 待做 | 在上述保障下测局部等待与短计划，使用主报告 E5、E6 的淘汰条件 |
| T09–T10 | 待做 | 真实应用、视觉、语音、模型对照。公布各应用支持及降级范围 |
| T11–T12 | 待做 | 复用、真人试用、对手配对实测、分发与恢复演练。按主报告第 9 节决定可否扩大 |

## 历史基线检查记录

2027-01-01，Apple M5，macOS 27.3.1。按工程手册配置本机模型组件和权重，运行以下命令。旧版面板检查默认把语音字幕放在顶栏，现分别覆盖居中与顶栏两种设置。

| 命令 | 结果 |
| --- | --- |
| `FUYAO_KEEP_LOGS=1 ./scripts/verify.sh` | Rust 267 项通过，含 test-support 重跑。Swift 共 371 项，12 项跳过，零失败。跳过项包括可选性能测试、语音回放、朗读服务与联网下载检查 |
| `FUYAO_TEST_PROFILE=release python3 -B -m unittest discover -s scripts -p 'test_*.py'` | 37 项通过 |
| `python3 -B scripts/panel_check.py` | 12 项通过 |
| 上述严格汇总 | 历史记录 45/45 完整，正常保存 40/40，负例误报 5/5，退出 1。尚未通过 T01 |

回退测试设施时可以单独撤回 `08b2d5d` 的工具改动。旧文档可从 `0630dbb` 按路径查看。测试工具和练习窗口改动没有改变日常任务的收尾策略。

## 决策和基线

- **2027-01-01 · 先核实再加速。** 固定模型等待 120 ms，均衡分步在无关数字跳动时读屏中位数从 5 次增至 38 次，任务从 1.288 秒增至 2.895 秒，每组 5 次。实验表明存在可消除的宿主等待。下一步先把“什么时候可以停”做可信，再减少等待。
- **2027-01-01 · 暂缓整体换模型。** [改述实验](evidence/phrasing.jsonl) 中 15 条只有 1 条正确走本机，4 条误入指引。[本机模型](evidence/episodes.jsonl) 与 [提示对照](evidence/notes.jsonl) 都是 45/48，失败从多做一步变成漏问。区分路线选择、模型和执行问题，后续按 E1–E8 逐项验证。
- **后续每次交接**保留日期、任务号、代码基线、环境、复现命令、成功数与总数、失败与跳过原因、耗时、回退办法和下一项。记录同一次提交的任务号即可追溯，避免为了写入自身哈希再做空提交。
