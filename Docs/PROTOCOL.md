# 协议

[首页](../README.md) · [架构](ARCHITECTURE.md)

当前 C ABI 为 `10005`，任务消息版本为 `1`。任务、语言解析和模型调用使用 UTF-8 JSON。工作簿和高频控件观察使用独立的字节缓冲区。以 [C 头文件](../Core/crates/ffi/include/fuyacore.h) 和 [Rust 消息类型](../Core/crates/protocol/src/types.rs) 为准。[协议样例](../fixtures/protocol/) 用于兼容性测试。

## 入口与所有权

| 入口 | 状态 | 用途 |
| --- | --- | --- |
| `fuya_core_*` | 每个任务一个句柄 | 版本、许可、派发、核实、撤销和报告 |
| `fuya_agent_*` | 每段交互一个句柄 | 窗口摘要、模型请求、流事件、控件定位和做法 |
| `fuya_report_call` | 无 | 报价与待办的视图，以及可选的二进制 XLSX 或 DOCX。用 `fuya_sheet_free` 整体释放一次 |
| `fuya_skill_call` | 无 | 中英指令、意图、算术、报价和待办 |
| `fuya_sheet_call` | 无 | 检查、匹配、填写和复核工作簿 |

调用方持有句柄并串行调用。Rust 不回调平台，也不替平台联网或操作文件。输入指针只需在调用期间有效。核心接口使用调用方的输出缓冲区，先查所需长度或按返回值扩容。独立返回的字符串用 `fuya_string_free` 释放。`FuyaSheetResult` 内的报告和字节统一由 `fuya_sheet_free` 释放一次。

## 核心

外层是 `{"v":1,"body":{…}}`。未知的主版本返回错误，不猜。时间一律是捕获时的单调毫秒数，由平台给出。

| 推入的事件 | 含义 |
| --- | --- |
| `startTask` `userInput` `cancel` | 开始、说话或打字、叫停 |
| `observation` | 看到的界面，注明覆盖了哪些范围 |
| `proposal` | 想做的一个动作，快路、做法和模型都走这里 |
| `confirmReply` | 用户对某次确认的答复，必须带回同一个 `confirmHash` |
| `platformReceipt` | 系统收下、拒绝，或者不确定 |
| `effectSignal` | 动作之后回读到的证据 |
| `permissionChange` `timerFired` | 权限变化、定时器到点 |
| `claim` | 「没有更多动作了」。只是申报，不算完成的证据 |

| 取走的命令 | 含义 |
| --- | --- |
| `dispatch` | 去做这个动作，并按 `expectedEffect` 回读 |
| `askUser` | 请用户确认、选择、授权，或看报告 |
| `cancel` | 撤掉还没做的 |
| `requestObservation` `scheduleTimer` `emitUI` | 再看一眼、定时、更新界面 |

### 动作

`proposed → ready → approved → dispatched`，之后由回读结果决定结局。

| 结局 | 含义 |
| --- | --- |
| `committed` | 回读证实了预期效果 |
| `needs_review` | 没看到证据，请人过目 |
| `uncertain` | 不知道系统做没做 |
| `failed` | 确定没做成 |
| `aborted` | 没有派发，比如过期或被叫停 |

核心检查每个被提议的动作。平台在派发后仍须确认应用、窗口和目标一致。

- 每句新话都让指令版本加一。旧版本的动作不能再派发。
- 用坐标定位的目标，观察超过 250 毫秒就算过期，要重新看。
- 确认绑定动作的内容哈希。对象、参数或预期效果变了，确认作废。
- 只有回读通过才能进入 `committed`。超时按 `needs_review` 处理。
- 只有重复做也无害的动作才会自动重试，最多两次。发送和删除结果不明时绝不重试。
- 撤销也是动作，同样过闸、同样核实，每个动作只能撤一次。
- 恢复快照时，已派发未核实的动作一律记为 `uncertain`。

### 闸门的答复

`allow`、`confirm`、`deny`、`rebind` 四种。后三种必须带原因码、给人看的解释和可行的出路，没有不作声的拒绝。

常规风险分五级。`read`、`navigate`、`reversible` 直接做，`irreversible` 和 `destructive` 先问。模型提出的工作簿修改即使写入新文件也带 `review=sheet`，必须确认。模型给的 `riskHint` 不参与判断。

### 报告

报告区分已核实、待复核、失败或未执行、不可撤回、仍可撤销。

## 智能体内核

`fuya_agent_call` 收 `{"op":…}`，回 `{"ok":…}` 或 `{"error":…}`。

| 操作 | 作用 |
| --- | --- |
| `configure` | 选定模型、是否已长期允许、是否脱敏。换到云端时返回 `restarted` |
| `begin` | 新的一句话，附带文件清单、已经做完的事、要不要带上界面。`hands` 为真时问答也可以转成动手，`during` 说明改口前正在做什么 |
| `observe` | 送入一次读到的控件树 |
| `disclose` `consent` | 取外发清单、记下用户的答复 |
| `request` | 造出要发送的网络请求。没有许可时返回 `consent_required` |
| `glance` | 拿一张已经许可过的局部画面单独问目标在哪，不进正在进行的对话。`chart` 表示视力表 |
| `finish` `abort` | 连接正常结束，或中途作废 |
| `bind` | 把模型说的一步变成核心认识的动作 |
| `results` | 送回执行结果。连续四轮没有进展时返回 `halt` |
| `find` `locate` | 按文字找控件，按长相找回控件 |
| `recall` `learn` `score` `habits` `loadHabits` `forget` | 学会的做法 |
| `explain` | 把网络错误说成人话，并指出值不值得重试 |

`bind` 出来的 `click` 可以带 `button=right`、`times`、`hold`，拖动另带落点：`onto` 是控件下标，没有编号时是 `to_x`、`to_y` 和说明它是什么的 `onto_name`。闸门连同落点的名字一起判断。

请求头里的密钥写成 `{key}`，平台在发送那一刻才换成钥匙串里的真值。

收到的网络字节原样送进 `fuya_agent_feed`，怎么切分都行。它返回下列事件。

| 事件 | 含义 |
| --- | --- |
| `thinking` | 在想，还没有能给人看的内容 |
| `text` | 给用户看的文字，代号已经换回 |
| `step` | 一步写完整了。`early` 为真时可以现在就做 |
| `usage` | 用量，含缓存命中 |
| `end` | `done`、`tools` 或 `broken`。`broken` 时这一轮的调用全部作废 |

## 用户意图与可用工具

`fuya_skill_call` 的 `resolve` 接收 `text`、`previous` 与 `context`。`context.tables` 只放已添加表格的文件名。返回 `scope`、`body` 和 `parsed`。能在本机算出的简单问题会有 `answer`。只有用户输入可以进入这个入口。模型、网页和工作簿里的文字都不能重新作为用户指令执行。

本机还可以使用 [fuyacontrol](../Core/crates/control/src/lib.rs) 的两项无状态操作。原生宿主先排除隐藏、禁用、受保护和不适合该动作的控件。输入只用当前可见的名称与不可编辑的分组标题，不提供已有字段值、开发者标识或路径。

| 请求 | 输入 | 返回 |
| --- | --- | --- |
| `matchControls` | `queries` 名称数组、`labels` 候选显示名数组、`fields` 是否只匹配可编辑栏位 | 每个查询对应一个从 0 开始的候选下标列表。同一批最多 64 个查询。 |
| `matchRow` | `label`、`within`、`labels`、`groups`。每个候选对应一组用于核验的行名。 | 只在行名完全一致的记录中匹配控件名，返回从 0 开始的候选下标列表。 |

`atRow` 命令的 `point=true` 只允许标示。选择时同时核对所在行和控件，任一改变都须重新定位。`requestField` 只有 `label`。宿主定位到唯一可编辑的普通栏位后，在本机问值。重名时选择编号仍处于 `form` 范围，避免点按或提交。收到值后重新核对旧值与控件身份，不将该回答拼到提示词中。

| `scope` | 模型可做什么 |
| --- | --- |
| `ask` | 平台允许时只有 `use_mac`，模型用它说明这件事要动手。有附件时另有 `read_file`。 |
| `web` | 根据当前查询的编号摘要作答，不带桌面、附件或其他工具。 |
| `guide` | 查看、提问、结束，或用 `point` 标出一个控件。 |
| `form` | 一次提出一组 `type`，或提问。字段和值须匹配原话，没有点击或提交工具。 |
| `auto` | 按任务选择 `act`、`look`、`read_file`、`write_file`、`ask`、`finish`。有工作簿时可加入 `fill_sheet` 和 `fill_cells`。 |

`bind` 返回 `verb=clarify` 表示当前提议到此结束。平台可根据 `reason` 显示同名目标的编号、在本机问缺少的值、报告找不到栏位或跳过明确排除的操作。选择和补值只送到当前有效的本机续接点，不自动补发给模型。新的指令、取消或窗口变化会使旧目标失效。

`request` 在本机信封中返回 `authorization`。`local`、`standing` 和 `session` 分别表示本机服务、长期许可和当前范围的一次授权。该字段不会成为发给模型的头或正文。平台仍需在发送时检查当前请求和许可范围。公开搜索、模型调用和可选云端朗读分别计量。

## 窗口观察

平台可以直接使用 JSON 的 `{"op":"observe","windowKey":"…","snapshot":{…}}`。大窗口建议使用 `fuya_agent_observe`。两条路径在 [Agent::observe](../Core/crates/agent/src/session.rs) 会合，共用编号、上下文和授权逻辑。二进制帧只在进程内借用，不上传，不保存。Windows 等其他宿主可以先实现 JSON 路径。

**FYO1 字节布局**

所有整数使用小端序。字符串为一个 `u32` 字节长度，紧跟无终止符的 UTF-8。空串长度为零。按下列顺序紧密排列，无对齐填充。

1. 四个 ASCII 字节 `FYO1`，一个 `u32` 节点数，一个 `u8` 不完整标志（0 或 1）。
2. 三个字符串分别表示应用名、窗口标题、进程内窗口标识。
3. 按原始数组顺序写每个节点。先写 `u32` 父节点下标加一，无父节点写零。父节点必须先于子节点。再写一个 `u8` 标志和一个角色字符串。
4. 标志从低位起依次表示 `enabled`、`press`、`edit`、`focused`、`secret`、`shown`，高两位必须为零。
5. 仅在 `shown && !secret` 时再写标签、值、开发者标识三个字符串。宿主在采集时将敏感性传给子节点。保留原始下标，编号仍可对应到平台私有的真实控件。

帧最多 32 MiB，最多 65,536 个节点，单个字符串最多 1 MiB。截断、无效 UTF-8、未知标志、越界父节点和尾部残留都会返回 `invalid_observation`，不会替换之前的观察。详见 [Swift 编码](../apps/macos/Sources/FuYaoKit/ObservationFrame.swift)、[Rust 解码](../Core/crates/ffi/src/observation.rs) 和 [对应测试](../Core/crates/ffi/tests/abi.rs)。

## 表格接口

`fuya_sheet_call` 接收 JSON 说明、目标工作簿字节和可选来源字节。模板、来源由宿主从用户提供的附件读取并核对摘要。Rust 不接收本地路径。

| `op` | 主要参数 | 结果 |
| --- | --- | --- |
| `inspect` | 无 | 可见工作表列表和有上限的文本预览 |
| `blanks` | `sheet` | 可见表头下已存在数据的行中，空白总数和最多 128 个示例地址 |
| `keys` | `sheet`、`sourceSheet`、`format` | 有同名列、非空标识唯一且两表能匹配的候选列名 |
| `match` | 同上，另加 `key` | 按列名匹配、保留已有单元格，返回已重新打开核实的工作簿 |
| `fill` | `sheet`、`changes` | 指定 A1 地址的修改和已核实的工作簿 |

前三种只读操作的输出字节数为零。来源格式为 `csv`、`tsv` 或 `xlsx`。文本表不接受工作表名。多张可见表时由宿主询问用户。`mergeSheet` 没有 `key` 时仅可先做 `keys` 并问用户。`verifyTemplate` 为真时先确认意指的模板。模型提议和直接指令的差异体现在确认环节，二者都只创建新副本。

## 兼容性

消息字段、头文件和跨语言测试一起更新。普通任务可直接用 JSON 重放。高频观察与工作簿保留独立调用，避免在每次模型交互中把大块数据编码成通用文本。性能和正确性验证方法见[实验记录](RESEARCH.md)。
