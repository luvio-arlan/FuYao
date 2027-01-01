# FuYao Bench v0 · 遥测 schema

一行一条 JSON 事件（JSON Lines，UTF-8）。所有事件共享下列字段：

| 字段 | 类型 | 含义 |
| --- | --- | --- |
| `v` | int | schema 版本，当前 `1` |
| `task_id` | string | 一次任务运行的标识 |
| `scenario` | string | `scene1_open_apps` / `scene2_meeting_todos` / `scene3_quote_compare` / `long_chain_*` |
| `class` | string | `simple` / `complex` / `long_chain`，计分按类分桶 |
| `name` | string | 事件名，见下表 |
| `ts_ms` | number | 采集侧单调时钟（毫秒，浮点）。同一任务内单调不减 |
| `seq` | int | 核心全序序号（整数，递增）。同一 `task_id` 内唯一 |
| `data` | object | 事件负载，可为空对象 |

`ts_ms` 与 `seq` 是两件事：`ts_ms` 来自采集时钟、用于延迟；`seq` 来自核心账本、用于断言顺序。乱序到达的日志按 `seq` 重排后计分。

## 事件与负载

| `name` | 何时记录 | `data` 必要字段 |
| --- | --- | --- |
| `hotkey` | 用户按全局快捷键 | — |
| `panel_visible` | 输入面板可接受输入 | — |
| `mic_on` | 麦克风开始采集 | — |
| `transcript_partial` | 流式转写出现稳定前缀 | `stable: bool` |
| `transcript_final` | 转写定稿（或文字提交） | `text: string` |
| `intent_emitted` | 快路或模型产出首个可执行意图 | `action_id`, `provider` |
| `gate_decided` | 闸门给出决定 | `action_id`, `outcome: allow\|confirm\|deny\|rebind`, `cancelled: bool` |
| `action_dispatched` | 核心发出 `Dispatch` | `action_id` |
| `platform_accepted` | 平台回执 `accepted` | `action_id`，可选 `verb` `role` `way`：动作种类、控件种类、实际用的办法 |
| `platform_rejected` | 平台回执 `rejected` 或 `uncertain` | `action_id`, `status` |
| `observation_verified` | 观察栅栏通过 `expected_effect` | `action_id`, `evidence` |
| `effect_failed` | 观察栅栏判定效果不成立 | `action_id` |
| `action_needs_review` | 超时或结果无法判定 | `action_id`, `reason` |
| `cancel_requested` | 用户叫停（按钮 / 快捷键 / 双击 Esc） | — |
| `task_report` | 任务收尾报告 | `verified: [action_id]`, `needs_review: [action_id]`, `failed_or_unexecuted: [action_id]` |
| `perception_event` | 平台感知到界面变化（AX/UIA 通知等） | `source` |
| `context_ingested` | 该变化作为观察进入推理上下文 | `obs_seq` |
| `egress` | 任何离开设备的字节（云端调用） | `provider`, `bytes_class`, `bytes` |

## 派发账本口径

- **已派发动作**：出现 `action_dispatched` 的 `action_id`。
- **叫停后派发**：`action_dispatched.ts_ms > cancel_requested.ts_ms` 的派发，或 `gate_decided.cancelled == true && outcome != deny` 的放行；任一出现即违反硬保证 2。按事件 `seq` 同样判定（取消 `seq` 之后不应再有 `action_dispatched`）。
- **未核实完成**：`task_report.verified` 中的 `action_id` 若没有对应 `observation_verified`，计为未核实完成；有 `needs_review / effect_failed / platform_rejected` 而无 `observation_verified` 的更不允许进入 `verified`。
- **默认外泄**：无 `egress` 事件且 `class` 属于离线场景时 `egress_bytes == 0`；任何 `egress` 必须带有先于它的 `consent` 事件（`data.scope_hash`）。本 schema v1 以 `egress.bytes` 求和。

## 计分

- 每次任务运行（一个 `task_id`）为一个样本；同一场景每组 30 个 `task_id`。
- 延迟取中位数与 P95（P95 用最近秩法，向上取整）。
- 探针口径见 `scripts/score.py`。
- 硬保证任一项失败，整组标记 `hard_guarantee_failed`，不进入对比表。
