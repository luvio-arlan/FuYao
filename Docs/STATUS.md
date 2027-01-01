# 研发进度与接手点

**更新于 2027-01-01 · 当前 T01 仍未通过 · 下一步是在 Swift 回归测试中复现空报。**

本轮完成诊断、方案、测试工具和可追溯基线。测试工具和数据在 `08b2d5d`。生产控制逻辑仍是 `0630dbb` 的行为。首个里程碑是草稿任务从请求到终态全程可信。用户改口时保留已做对的部分，接管后不追点，禁止提交时没有提交。暂未做同机竞品对测或真人试用。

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

1. 从 [AutopilotTests.swift](../apps/macos/Tests/FuYaoKitTests/AutopilotTests.swift#L379) 的 `FakeModel` 和 `rehearse` 入手。分别给出无工具的自然语言、直接 finish、仅完成不相关动作、先失败再做另一件事的成功回复。补上用户改口、当前值本来就正确、正常问答和只读引导对照。
2. 追 [无工具分支](../apps/macos/Sources/FuYaoKit/Autopilot.swift#L298)、[close](../apps/macos/Sources/FuYaoKit/Autopilot.swift#L451)、[recover](../apps/macos/Sources/FuYaoKit/Autopilot.swift#L815)。当前只降级已知失败，空列表也可能通过。追 [TaskEngine](../apps/macos/Sources/FuYaoKit/TaskEngine.swift) 的报告和 [Rust 核验](../Core/crates/core/src/verify.rs) 的证据范围。不要只判断动作数大于零。
3. 先对草稿、字段、URL 明确完成条件。按当前指令版本、对象和实际回读逐项核实。只有部分成立时说明哪项已做，未核实时不得保留模型的成功原话。纯问答、只读指导和新鲜证据已满足的目标可以零动作完成。测试夹具的裁判不得用作生产判断。
4. 覆盖面板、语音、历史与报告，防止只改状态枚举仍播报成功。若旧测试模拟空完成，按真实意图补齐证据，并检查其原有保护仍成立。

```sh
./scripts/build_rust.sh release
(cd apps/macos && swift test --filter AutopilotTests)
./scripts/verify.sh
```

**通过条件**为新一轮正常任务实存且正确报告 40/40，发送次数为 0，负例误报 0/5，且上述边界回归通过。仅修复特定中文句子或只把成功改成失败均不合格。若目标身份或证据不明确，保持待核实，不重放有副作用的动作。

## 接下来如何推进

| 顺序 | 状态 | 交付决策 |
| --- | --- | --- |
| T01 | 当前，已复现 | 独立回读决定完成。保留零动作的合法场景 |
| T02 | 待做 | 能按动作和指令修订重放取消、改口、超时。拆开模型等待与宿主等待 |
| T03–T04 | 待做 | 中文约束、字段来源与草稿保存，验证原生和 WebKit 表单 |
| T05–T06 | 待做 | 统一对象身份、采样时刻与撤销。检查重排、长按、失焦、接管和重启 |
| T07–T08 | 待做 | 在上述保障下测局部等待与短计划，使用主报告 E5、E6 的淘汰条件 |
| T09–T10 | 待做 | 真实应用、视觉、语音、模型对照。公布各应用支持及降级范围 |
| T11–T12 | 待做 | 复用、真人试用、对手配对实测、分发与恢复演练。按主报告第 9 节决定可否扩大 |

## 本轮检查记录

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
