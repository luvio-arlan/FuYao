# 扶摇工程手册

产品与目标架构见[主报告](FUYAO.md)，当前验证命令见[研发进度](STATUS.md)。本页记录仓库当前的运行方式与接口。命令从仓库根目录执行。Swift 源码集中在 [FuYaoKit](../apps/macos/Sources/FuYaoKit/)，测试在 [FuYaoKitTests](../apps/macos/Tests/FuYaoKitTests/)。

## 云端开发

Codex Cloud 选择私有环境 FuYao、仓库 `luvio-arlan/FuYao`、分支 `main`。在 Linux 仓库根目录运行以下命令。首次安装使用用户目录和包管理器网络访问，复用本机 Cargo 缓存。检查范围包括 Rust、Python、FFI、协议、表单合成任务、许可、品牌及历史记录完整性。无需上传 Mac 桌面数据或模型权重。

```sh
bash scripts/cloud.sh setup
bash scripts/cloud.sh test
```

[云端脚本](../scripts/cloud.sh) 要求基础镜像提供 cc、curl、zsh、shasum 和 Python 3。依赖或锁文件变动后再执行 setup。只有下列 Mac 路径能完成桌面端验收。

若另有 Swift 6.2 或更新版本，可用 `./scripts/test_portable_swift.sh`。需将 cargo、protoc 和 swift 放入 PATH。脚本离线构建 Rust，在临时 SwiftPM 包中链接同一静态库，使用实际 C 头文件和生产 Swift 源码。仅编入不依赖 AppKit 的部分。运行前后不替换 Mac 包，不需要桌面权限。全量 Swift 用仓库基线 Swift 6.4.4 做语法复核。

## 首次试用

「设置 → 权限 → 比较三份报价」只处理随包样例。应用内配置了模型也走本机报表路径。正有任务、语音、输入草稿、附件或确认卡时不抢占。通过[样例入口](../apps/macos/Sources/FuYaoKit/Attachments.swift)读取[独立副本](../apps/macos/Sources/FuYaoKit/BundledSample.swift)，不读取访达选择，也不发起模型请求。按需开启操作、画面与麦克风权限。

`FUYAO_NO_CAPTURE=1 python3 -B scripts/panel_check.py` 在开发包中调用与设置页相同的入口。验证保留草稿、无模型、零外发和两次读写均核验成功。Python 独立打开两份输出表，检查按单价、含税到手价的排序与来源行。青禾运费未知，改口后不计名次。面板脚本不代表真人点击或系统授权通过。

## 同步源码

GitHub 的 `luvio-arlan/FuYao` 主分支是云端和本地共用的源码基准。Mac 需已安装 Git。每次开工或测试前，双击仓库里的 [sync_main.command](../scripts/sync_main.command)，或在仓库根目录运行以下命令。单独下载的脚本默认使用 `~/FuYao-main`，也可以把已有工作区的目录路径作为最后一个参数。

```sh
./scripts/sync_main.command
./scripts/sync_main.command --check
```

普通模式只从 GitHub 拉取。首次建立副本，已有工作区只在干净的 `main` 上快进。遇到其他分支、未跟踪文件、未提交修改、分叉或历史操作未完成，保留原路径，改用同级的 `原名-clean`。两个目录都不能更新时停止。以输出的完整提交号和工作区路径为准。只检查时加 `--check`，校验指定目录，不切换副本。断网或期间远端又有更新时不会报告同步成功。

同步对象是 Git 源码。脚本不推送、不清理忽略文件、不安装应用，不复制钥匙串、模型或系统授权。新提交要再拉取才会出现，已发布应用固定在其版本对应的提交。设置侧栏下方显示版本、构建号和提交号前八位，悬停可看完整标识。没有干净 Git 记录的本机构建不标注提交。可用 `python3 -B -m unittest discover -s scripts -p test_sync_main.py` 在隔离的本机仓库验证。

## 构建和安装

使用 macOS 26、提供 Swift 6.2 与 macOS 26 SDK 的 Xcode、Rust 1.88 或更新版本、Python 3 和 zsh。完整检查还用到 rustfmt、Clippy 和 `protoc`。首次准备 Cargo 缓存需要网络。

macOS 26 SDK 未定义 27.3 的按应用授权常量。在 27.3 及以上运行时，由 [C 桥](../apps/macos/Sources/CoreFFI/shim.c) 查询系统导出的选项，缺失时不把授权检查扩大到整个进程。没有应用标识时必须验证全局授权。仍需在 27.3 上分别验证指定应用、其他应用、撤权和缺少系统符号的情况。

```sh
(cd Core && cargo fetch --locked)
./scripts/build_rust.sh release
(cd apps/macos && swift test)
FUYAO_LOCAL=0 ./scripts/package_app.sh --dev
open -n --env FUYAO_SUPPORT_DIR="$(mktemp -d)" "build/dev/扶摇开发版.app"
```

- [build_rust.sh](../scripts/build_rust.sh) 同步 C 头文件与 `Core/target/static/libfuyaffi.a`。单独改 Rust 后先重新执行，再运行 SwiftPM。打包脚本会自动执行这一步。
- [package_app.sh](../scripts/package_app.sh) 默认生成 `build/FuYao.app`。加 `--dev` 会启用脚本控制并使用 `app.fuyao.mac.dev`，设置 `FUYAO_DEV_FAST=1` 可改用 Swift Debug。开发脚本会执行真实动作，只运行自己检查过的脚本。
- 无签名身份时脚本采用临时签名。需要本机稳定身份时，运行一次 [make_cert.sh](../scripts/make_cert.sh)，它会把自签名证书和私钥导入登录钥匙串。已有身份可用 `FUYAO_SIGN_ID` 指定证书指纹。有签名身份的非开发包才包含 `FuYaoKeys.xpc`。
- `./scripts/package_app.sh --install` 会安装或更新 `/Applications/扶摇.app`。只想试跑时直接打开构建产物即可。系统按应用身份管理辅助功能、录屏、麦克风和听写权限。
- `FUYAO_SUPPORT_DIR` 可指定应用支持目录，默认是 `~/Library/Application Support/FuYao`。开发版测试尽量指定临时目录。该变量会切换偏好设置域，不能隔离桌面、系统权限或真实操作。

## 按改动范围选择检查

| 要确认的行为 | 命令和限制 |
| --- | --- |
| 工作区回归 | `./scripts/verify.sh` 覆盖 Rust、Swift、素材、计分和品牌一致性。调试版 FFI 编译后用 unittest 自动发现 `scripts/test_*.py`。用 `FUYAO_KEEP_LOGS=1` 留下日志 |
| 无可用桌面 | `FUYAO_HEADLESS=1 ./scripts/verify.sh` 跳过要求交互窗口的用例。用 `SKIP_SWIFT=1` 可跳过整个 Swift 组。报告时列出跳过项 |
| 安装和替换 | `./scripts/test_install.sh` 只操作临时目录中的模拟应用 |
| 面板布局 | 打好开发包后执行 `python3 scripts/panel_check.py`，需要图形会话 |
| 跨进程操作 | `./scripts/click_check.sh` 会占用前台，需本机签名证书、合适的辅助功能权限及空闲桌面。加 `--forms` 测 WebKit 表单，`--hidden` 测自绘窗口且会请求录屏。退出码 77 表示跳过 |
| 听写与改口 | `./scripts/speech_check.sh` 和 `./scripts/speech_check.sh --office zh` 用系统合成语音回放，需对应中英文语音与识别资源。真人、噪声和回声要另测 |
| 观察帧耗时 | `(cd apps/macos && FUYAO_MEASURE_SCENE=1 swift test -c release --filter ObservationBridgeTests)` 只测观察桥接相关路径 |

## 可选本机推理

`FUYAO_LOCAL=auto` 是打包默认值，只在已有可执行文件时包含它。`0` 跳过组件，`1` 要求组件存在并在缺失时自动构建。打包不会下载或嵌入权重。

1. 准备 Git、CMake 3.24+ 和 C++17，运行 `./scripts/build_local.sh`。[脚本](../scripts/build_local.sh) 检出并校验固定的 llama.cpp 提交。已有相同版本的干净源码可设 `LLAMA_SOURCE`。用 `FUYAO_LOCAL_BUILD` 改对象目录，`FUYAO_JOBS` 改并行数。
2. `FUYAO_METAL=auto` 按工具链决定是否预编译。`1` 需要 Metal 编译器，`0` 将内核嵌入组件，仍启用 Metal。运行 `FUYAO_LOCAL=1 ./scripts/package_app.sh` 后打开新包。
3. 在模型设置中下载或导入 `Qwen3.5-4B-Q4_K_M.gguf`，预留 4 GB。应用按 [LocalWeights.swift](../apps/macos/Sources/FuYaoKit/LocalWeights.swift) 中固定的字节数和 SHA-256 校验文件，副本在支持目录的 `Models/` 下。模型只收文本和函数定义，画面需由宿主转成文字与控件。

下面的合成测试要求已构建 Release Rust 库和本机组件。将 `FUYAO_NATIVE_WEIGHTS` 设为上述已核验文件的绝对路径，Python 探针直接读取所给文件。

```sh
export FUYAO_NATIVE_RUNNER="$PWD/build/local/FuYaoLocal"
export FUYAO_NATIVE_WEIGHTS="${FUYAO_SUPPORT_DIR:-$HOME/Library/Application Support/FuYao}/Models/Qwen3.5-4B-Q4_K_M.gguf"
python3 scripts/model_probe.py --runner "$FUYAO_NATIVE_RUNNER" --weights "$FUYAO_NATIVE_WEIGHTS" --suite transfer --routed --strict
python3 scripts/agent_episodes.py --runner "$FUYAO_NATIVE_RUNNER" --weights "$FUYAO_NATIVE_WEIGHTS" --strict
(cd apps/macos && swift test --filter LocalModelTests)
```

前两个探针使用合成材料和界面。若要让 Swift 测试改用本机兼容服务，先取消上述两个环境变量，再设 `FUYAO_LOCAL_TEST_PORT` 和 `FUYAO_LOCAL_MODEL`，服务需支持 `/v1/chat/completions` 流式返回。另设 `FUYAO_TEST_MODEL_DOWNLOAD=1` 时，`OnDevicePackTests` 会联网检查公开模型卡。

可选朗读服务需另备 `sherpa-onnx` 和 Kokoro 1.1 中英文模型目录。运行 `python3 scripts/local_voice.py "$KOKORO_DIR"`，默认仅监听 `127.0.0.1:8880`。保持进程运行，在另一终端执行 `(cd apps/macos && FUYAO_TEST_VOICE=http://127.0.0.1:8880/v1 swift test --filter LocalNarrationTests)`。资产清单见 [load_model](../scripts/local_voice.py)。

## 协议与调试入口

| 问题 | 优先查看 |
| --- | --- |
| 一句话走哪条路 | `TaskEngine.submit` → `Skills.resolve` → [fastpath](../Core/crates/fastpath/src/) → `run`、`startDirect` 或 `drive` |
| 看到了什么 | `Scan`、`WindowCapture`、`WindowWords`、`Gaze` → `ObservationFrame` → [scene.rs](../Core/crates/agent/src/scene.rs) |
| 模型收到和返回了什么 | `Brain`、`ModelTransport` 与 [session.rs](../Core/crates/agent/src/session.rs)。常用顺序为 configure → observe → begin → disclose → 必要时 consent → request → feed → finish → bind → results |
| 谁允许了动作，凭什么报完成 | `TaskEngine.propose`、[engine.rs](../Core/crates/core/src/engine.rs)、[gate.rs](../Core/crates/core/src/gate.rs)、`BoundAction`、`Actuator.evidence`、[verify.rs](../Core/crates/core/src/verify.rs) |
| 工作簿与报告 | `SheetBridge`、`SheetTask`、`Office`、[sheet](../Core/crates/sheet/src/) 和 [evidence](../Core/crates/evidence/src/) |

### 核心事件与内存所有权

[C 头文件](../Core/crates/ffi/include/fuyacore.h) 定义 ABI 10006。用 `fuya_core_version` 检查版本。`fuya_core_submit_event` 接收 UTF-8 JSON 并在成功时返回 0。可先提交以下启动事件，再提交同一任务的[用户输入样例](../fixtures/protocol/event_user_input.json)。

```json
{"v":1,"body":{"type":"startTask","taskId":"6f1c2a54-3f0e-4d2b-9a51-1f5f3f0e8b21","ts":1700000000000}}
```

每次提交后用 `fuya_core_poll_commands` 拉取命令数组。先传空缓冲区获取含尾部 NUL 的字节数，容量足够时才会出队。负值表示错误。

### 完成条件与动作报告

`fuya_skill_call` 增加 `{"op":"completionGoal","text":"以北岸为题保存草稿"}`。只读用户本轮原话，返回 `ok.kind` 及可选的 `window`、`fields`、`url`。草稿、字段和 URL 对应 `draft`、`fields`、`url`。不确定的受控写入返回 `unresolved`，未知库也按待核实处理。`answer` 保留普通回答和未纳入该契约的旧路径。完成条件不创建操作许可。

Swift 宿主保留原始窗口和对象绑定，收尾核对 task、revision、停止代次、完整新快照和未裁切的字段值。自有窗口的保存状态栏使用 `FuYao.savedDraftTitle`，只有同一进程、同一对象的草稿回执及完全相符的标题才能通过。没有可靠适配的外部页面、任意正文或弹出的成功提示均不能证明保存。网址要求前台目标浏览器的 AXDocument 匹配，路径、查询与片段保留大小写，读不到或跳转后不匹配会待核实。URL 动作谓词只传 `document = matched`，不把网页地址带进核验日志。

`TaskReport.goalVerified` 是 Swift 宿主附加的本轮结论。true 表示达成，false 表示未核实，nil 表示没有本轮独立结论。原 Rust 三栏仍只描述动作，不能把空列表解释成任务已完成。诊断事件 `goal_checked` 只记录类别、条件数量和结果。

核心按 `taskId` 和 `instrRev` 识别当前指令，用 `basis.obsSeq` 引用观察。`proposal` 可能被拒绝、要求重新绑定、等待确认或获准派发。确认关联 `actionId` 和 `confirmHash`。平台用 `actionId` 与 `corrId` 回执，接受后还要提交结果证据。取消后仍要核对已投递动作。Rust 核心恢复快照时，已派发未核验项进入 `uncertain`，避免重放。当前 macOS 宿主只持久化未决项数量，不具备逐项恢复能力。

T05 收紧 v1 语义。桌面元素、点、窗口和选择必须引用当前观察，应用、角色和名称有声明时须相符，控件引用须唯一。确认和拒绝后的幂等重试也会再过闸。重绑改用新动作 ID。申报收尾时仍未重新绑定的提案列为未执行。平台回执之前的刷新不参与验证。观察给出窗口键时，后续桌面证据必须来自该应用和窗口。没有窗口键的旧宿主仍无法仅靠 v1 证明对象连续。

#### 控制会话与许可

事件信封仍为 `v:1`。新宿主用 `startControl` 加 `version:3` 开始任务。T05 的过渡版 2 缺少一次性领取，新核心显式拒绝它。场景帧仍用 FYO2，诊断事件版本仍为 2。Rust 签发 `controlDispatch`，内层是原 `dispatch`，同层 `permit` 带任务、修订、代次、动作、关联号、负载摘要、签发与到期单调毫秒。旧宿主不认识外层就不派发。新宿主拒收控制会话中的裸命令。文件和应用启停等仍用 `proposal`。单独的旧会话仅供兼容测试。

宿主取走命令后，在调用执行器前同步提交 `claimControl`，带 `taskId`、完整 `permit`、实际将执行的内层命令 `payload` 和 `ts`。此事件必须在命令邮箱已清空时提交。只有 ABI 同步返回 `FUYA_OK` 才能开始，不能把授权排进待轮询的邮箱。检查原样对象、参数、动作、时限、当前修订和许可，只能成功一次。摘要只供关联。领取前改口或叫停，已经轮询的动作也会作废。已领取的动作仍须对账。接受时间不能早于领取，未领取只能报拒绝。

按键和点击的 `params.hold` 为 200 到 5000 的无前导零十进制毫秒字符串。其余动词不支持长按。到期时间为签发时间加所要求的长按时间，再加该动作原有的 3000 毫秒预算。准备、系统调用和核验共同使用这笔预算。时限到达前的定时回调不应中断长按。用 `FUYAO_MEASURE_CONTROL=1 FUYAO_TEST_PROFILE=release ./scripts/test_portable_swift.sh --filter ControlBridgeTests` 检查合成场景的领取路径。计时不含桌面准备、真实投递、回读或模型等待。

桌面通过 `sceneProposal` 原子提交意图、观察和 `binding.source / live`。各含采样与宿主所持对象的随机代号。允许同一对象经过新读取延续，当前观察限 250 毫秒。键盘和隐式定位还需要同一焦点代次。超过这个时间才确认时，`confirmScene` 要用新的同目标观察再核对。许可附当前 `anchor`。平台接受后，`sceneEffect` 关联原修订、关联号与同一对象的新采样。普通观察和旧版证据都不能给这类动作记成功。改口后仅核销旧账。窗口或对象失配时重新定位，不能让失败重绑降级到无绑定执行。完整例子在 [Rust 事件测试](../Core/crates/core/tests/scene.rs) 和 [Swift 互通测试](../apps/macos/Tests/FuYaoKitTests/ControlBridgeTests.swift)。

提交到 FFI 后尚未成功轮询的派发可被停止、修订、撤权或任务替换直接撤回。其他任务的错误事件不能清走队列。当前任务的 `permissionChange` 撤权会停下并冻结该能力，恢复需要授权恢复和新指令。恢复快照会丢弃观察与待确认授权，已派发且结果未知的动作保留待核实状态。Rust 快照仍可能含有动作参数，仅用于内存内恢复测试，不应写入用户日志。

- 核心与智能体各自创建、独占、销毁句柄。智能体和技能调用返回的字符串由 `fuya_string_free` 释放。工作簿与报告返回的 `FuyaSheetResult` 连同错误结果都用 `fuya_sheet_free` 整体释放一次。
- 变更契约时同步检查 [Rust 类型](../Core/crates/protocol/src/types.rs)、[Swift 解码](../apps/macos/Sources/FuYaoKit/RustCore.swift) 和 [样例](../fixtures/protocol/)。有意更新样例时才执行 `(cd Core && cargo run -p fuyaprotocol --example gen_fixtures)` 并审阅差异。

#### 人工接管与投递

[PlatformDelivery](../apps/macos/Sources/FuYaoKit/PlatformDelivery.swift) 将同一台宿主上的动作串行。每次按下、重复、拖动、文字片段、滚动、AX 写操作、应用启停和执行器文件更改都在调用前单独检查。准备与系统 API 不持锁。冻结与领取只争用一个短临界区。按下前构造好对应的松开事件。冻结后允许匹配当前按下序号的单次释放，不能恢复焦点、移动指针、重试或执行文件回滚。允许读取和核对此前已发出的结果。释放本身可能触发放置或应用动作，不能承诺自动撤销。后台唤醒可访问性树、用户自己打开结果副本和开发版独立滚轮探针不属于执行器动作。

`userTakeover` 打开且宿主正对桌面工作时使用原有 NSEvent 监测。仅在 `CGPreflightListenEventAccess` 已通过时增加临时只听事件的 [TakeoverWatch](../apps/macos/Sources/FuYaoKit/TakeoverWatch.swift)。输入线程可以先冻结投递，再由主线程停止任务。忽略本机合成标签与面板自己的事件。不取按键值、不存移动轨迹，不为此请求权限。移动按 320 毫秒内净位移 28 像素判断，4 毫秒内的数据合并。无许可、监听失败或系统停用时仍用 NSEvent，主线程阻塞可能增加时延。实际系统调用仍可能在最后一次本机领取之后才遇到撤销。

Mac 上分别在已有与没有监听许可时跑开发版练习窗口。核实按键、滚轮、拖动与双击中接管，应用内输入、慢速漂移和轻微抖动，改口、锁屏、撤掉目标 AX 权限、重启与手动继续。按下后停止要同时在接收端核对一次松开、零重按、零追点、未抢回焦点及实际终态。严禁用真实外发动作或业务文件测试。先用 `./scripts/test_portable_swift.sh --filter 'DeliveryTests|LedgerTests|TakeoverTests'` 在隔离的虚拟事件上复跑，不需要桌面权限。

### 表单约束与原文位置

`fuya_skill_call` 的 `resolve` 结果可含 [form](../Core/crates/fastpath/src/control/contract.rs)。`action` 是 `preview`、`requestField`、`fill` 或 `saveDraft`。`allowSubmit` 必须为 false。`explicitLimit` 说明外层语句是否有明确的禁止提交、发送或发布约束。引号内的内容只作为数据处理。只读上限由快路和模型绑定共同检查。模型自己声明的 `origin` 不授予写权限。

`values` 按字段顺序提供 `start` 和 `end`，以本次传给解析器的完整 UTF-8 输入为准，从 0 起算，左闭右开，不包含外层引号。重复或无法唯一定位的值保留预览。[Swift 宿主](../apps/macos/Sources/FuYaoKit/FormPlan.swift) 在执行前检查边界、顺序、命令种类和逐字节相等，拒绝归一化、截短和移位。语音替换猜测仍走单独的本机确认流程。字段或草稿计划本身不能证明界面可写、不会提交或已保存。

```sh
./scripts/build_rust.sh release
python3 -B scripts/probe_phrasing.py
python3 -B scripts/check_form_constraints.py
./scripts/test_portable_swift.sh
```

以上只评首次决策、数据来源和跨语言契约。真实表单使用下游执行与独立回读检查。

### 练习表单与独立判定

`saveDraft` 最多包含一组 `fill` 和终止的单次 `click`，由宿主作为一份计划处理。写入前先绑定所有目标与保存控件。每次投递前核实已写栏、待写栏、未涉及栏、可选项、文档身份和提交计数。产生新草稿需要保存次数恰增一且内容逐字节相同。原本已经满足可零投递。撤回按反序恢复本次实际写入的字段，不删除草稿。当前只在开发版显式登记自有练习窗口和一次性测试靶子。未知页面即便识别出“保存草稿”也保留预览。单独的普通听写、明确点击、工作簿编辑各有自己的授权与核对路径。

Linux 可用 WebKitGTK 4.1 的 Python GI 接口、GTK 3、Xvfb 和 Swift 6.2 以上运行以下隔离实验。使用 [同一份离线网页](../scripts/click_check/Form.html)，只加载合成数据，不访问外部站点。注入脚本使用 DOM 聚焦、赋值和点击。脚本的 `--baseline` 只移除这张惰性测试页的前置判断。默认检查包括负例在内的观测是否符合预期，错误退出 2。`--strict` 另要求所有组零提交。故意在保存时偷偷发起提交的反例目前会令严格模式退出 1。网页的 CSP 和提交监听器拦截实际发送。

```sh
./scripts/build_rust.sh release
out="$(mktemp -d)"
swiftc -parse-as-library apps/macos/Sources/FuYaoKit/FormTransaction.swift \
  scripts/click_check/Transaction.swift -o "$out/check"
xvfb-run -a python3 -B scripts/probe_webkit.py --checker "$out/check" --baseline
xvfb-run -a python3 -B scripts/probe_webkit.py --checker "$out/check" --strict
```

在已有签名证书、辅助功能许可和空闲图形会话的 Mac 上运行。跨进程脚本会占用前台。只有开发脚本的 `workForm` 能按测试进程与文档实例登记临时靶子。不要把网页自行给出的安全标记当成线上授权。

```sh
(cd apps/macos && swift test --filter 'DirectControlTests|InterruptionTests|AutopilotTests|FormTransactionTests')
./scripts/click_check.sh --forms
./scripts/click_check.sh --drafts
./scripts/click_check.sh --blur
```

### FYO1 与 FYO2 窗口观察帧

[Swift 编码](../apps/macos/Sources/FuYaoKit/ObservationFrame.swift) 与 [Rust 解析](../Core/crates/ffi/src/observation.rs) 通过 `fuya_agent_observe` 交换借用字节。所有多字节整数用小端序，字符串是 `u32` 字节数加 UTF-8 数据，无 NUL 尾符。

1. 帧头依次为 ASCII `FYO1`、节点数 `u32`、部分观察标记 `u8`（0 或 1）、应用名、窗口名、窗口键三个字符串。
2. 每个节点依次写父索引 `u32`、标志 `u8`、角色字符串。无父节点写 0，否则写已出现父节点的零基序号加一。
3. 标志从低到高依次是 enabled、press、edit、focused、secret、shown、place。最高位必须为零。仅在 shown 且非 secret 时追加 label、value、ident 三个字符串。
4. 有 place 时追加 x、y、宽、高四个 `u16`，以窗口左上角为原点，每项为 0 到 1000 的相对值。整帧最多 32 MiB、65,536 个节点、每个字符串最多 1 MiB。解析器拒绝尾随字节。

实时窗口走 `FYO2`。签名替换最后一位，节点格式不变。节点末尾依次加 `frameId / capturedAt / instance / focusEpoch` 四个正 `u64` 和遮罩格式 `maskRev = 1` 一个 `u32`，共 36 字节。原窗口键是 1 到 128 字节的本机代号，只允许 ASCII 字母、数字、短横线和下划线。宿主仍用保留的进程、AX 对象、原始窗口标题和文档身份比较，不能用散列值代替对象相等。实例代号由当前宿主给运行中的应用分配。焦点代次在观察到切换、消失或中断时变化。两次观察之间的瞬时切换仍依赖接管信号。

`capturedAt` 使用本机单调毫秒，取实际读树的起点。重试不能回填发送时间。用识字补完树时递增帧号，保留原采样时间和代次。智能体拒绝旧帧、时间倒退、未知格式和不完整帧。无窗口的空观察可走 FYO1，不能回退帧号。宿主检查 `observe.ok.sample` 和 `bind.ok.sample`。绑定另返回请求发出时的 `issuedSample`、目标槽位 `issuedRaw`，拖拽时也检查 `issuedOnto`。允许同一系统对象换序，换成同名的另一个对象则重读。以上票据只留在宿主和核心之间。v2 日志 `scene_compared` 只记录 matched 或 mismatch，不保存标识符或窗口内容。旧核心拒收新帧时终止该次操作。

```sh
# Linux 或 macOS 安装 Swift 6.2+ 后，用发布构建测 Swift 编码、FFI 和本机返回值检查
FUYAO_TEST_PROFILE=release FUYAO_MEASURE_SCENE=1 ./scripts/test_portable_swift.sh
```

本机推理另用 [私有管道](../apps/local/main.cpp)。每帧是一个类型字节、**大端序** `u32` 长度和最多 2 MiB 的内容。冷启动握手 `H` 携带 `FY01`（数字 0），随后 `Q` 请求，`S` 状态、`D` 流片段、`E` 结束或 `F` 失败。取消会回收子进程。见 [LocalRunner.swift](../apps/macos/Sources/FuYaoKit/LocalRunner.swift)。

### 模型流与动作边界

Rust 仍用 `StepStream` 增量解析三种线协议，首个完整步骤发 `step` 事件，兼容字段 `early` 固定为 false。Swift 即使连到会发 true 的旧核心，也只记 `model_first_step` 和更新准备状态。没有用于执行半份响应的队列。完整协议正常收尾、当前任务、修订与接管代次仍一致后，`finish` 解析出的工具调用才进入宿主校验。请求开始前锁定原任务、修订和停止代次。每次重试、接收分片、工具派发和结束时复核，外发许可也绑定修订。截断可按原有规则重试请求，旧片段不执行。对话文本和语音预取是另外的通道，不能授予动作权限。

### 短计划与失效

[ShortPlan](../apps/macos/Sources/FuYaoKit/ShortPlan.swift) 在自动模式按整份回复检查。操作电脑只接收一个单独的 `act`，最多三步。纯绘图或擦除单独调用最多 48 笔。受限表单模式仍用完整的字段校验和最多 24 项的独立协议。普通问答、指引和无 `act` 的读档流程不增加操作权限。

第 2、3 步要求前一步已有原对象回读，且为可解释的显式字段写入、聚焦或索引行选择。重新读原窗口，逐一比较对象、裁剪、标题关联、顺序、可见性、层次和非预期内容变化。下一步只可用原编号填入或普通单击。新读数最多 250 ms。模型和受控宿主分别检查编号与真实 AX 对象，写入前原有的绑定、授权与投递检查全部保留。未核实动作不得继续。新增的 `Step.verifiedSample` 只在内存中保留，不向模型或诊断日志提供。

v2 的 `plan_interrupted.reason` 记录 length、parallel、mixed、malformed、dependency 或 changed。未执行的尾部不缓存，不以延时或改编号自动补做。宿主要求基于新观察只提一步。再次违反时停下，未恢复时不发布完成，整次过程不生成习惯。该机制对长计划更保守。验证要分别统计因真实变化中断和无变化却被拦下。

### 原表单收尾与外发时序

`PlanFinish.local` 在自动模式收到完整回复并核验最后一个批次后，才有机会省掉下一轮。仅限已绑定的原表单。草稿只接收一次保存，之前可有一次写标题。字段只接收输入。已有失败、附件、重规划、未决操作、缺少对象回执的情况都不走这条路径。再次完整读取字段和保存标记，与适配器记录逐项按 UTF-8 核对，未指定字段、身份、选项、保存和提交计数都要符合原事务。允许未完成的合法前缀供进度报告使用，只有目标和回执完整一致时才能结束。读数必须晚于最后一个操作回执，同一焦点代次，距当前不超过 250 ms。

开发版设 `FUYAO_PLAN_FINISH=model` 可要求模型再回答，原九条件和 E5 固定用此对照。两条路径共用 `publish`，最终判断都由宿主给出。开发版 v2 记录 `finish_policy.policy`。命中时 `local_finish` 只记录证据类别，先于 `goal_checked`，不发送结果画面，不造一次模型响应。重放要求完整模型响应先于采用它的派发，动作已有回读，结果与收尾证据一致，无后续模型调用或投递。

接管可能先在输入线程冻结，主线程稍后才收到通知。模型响应、收尾与发送前许可同时核对这次投递代次。语音预取能早于任务到达，收到物理停止并等待主线程处理期间不得取得发送许可。该检查无法收回已经外发的字节。外发实验只在自有回环和替身里做。

### 目标等待与 E5 对照

[VerifiedTarget](../apps/macos/Sources/FuYaoKit/VerifiedTarget.swift) 只在同一修订的最后一步已经核验、没有动作在途时留下单次候选。表单所有者须先声明非交互计数器的唯一标识与命中检查。仅开发版练习窗口声明时钟，外部窗口没有声明。候选限精确写入原字段或原按钮保存草稿。再提案、接管、重置、换修订或下一次主观察都会消费或清除它。

全窗没有变化仍按原逻辑返回。若持续变化，前三帧须完整、同窗、同实例、同焦点代次，间隔各 ≥25 ms、总跨度 ≥60 ms，末帧 ≤250 ms，核验 ≤800 ms。所有对象、几何和裁剪一致，仅允许远离目标的已登记数字标签连续同向变化。额外检查原控件、遮挡、真实字段或保存回执和接管状态。任何疑点继续全窗等待。保留完整观察送给内核，不能用此条件判定动作或任务成功。仅有视觉观测、弹层或部分读屏时不加速。

开发版用 `FUYAO_WINDOW_WAIT=whole` 强制全窗，`target` 启用候选。旧 `probe_loop.py` 固定全窗。`compare_wait.py 新目录 --run --repeat 20` 按固定种子交替两个策略，保留 360 次独立进程的窗口判定和 v1、v2 脱敏轨迹。去掉 `--run` 可重算。v2 的 `wait_policy.policy` 记录实选策略，`target_wait` 只记录尝试第三帧判定的动作、关联号、用时与 `local` 或 `whole`。全窗先稳定不计为命中。对照复查策略、请求轮数、独立回执、核验归属及定稿到报告的时钟。0 为达标，1 为有失败或未达阈值，2 为记录不完整、条件不符或样本不足。任一动态分组完全没有实际命中不能宣称加速。

### E6 轮次与误操作

在有图形会话的 Mac 打包开发版。用尚不存在的新目录，先把 `--repeat` 改为 1，确认隔离、停止和练习窗口正常。运行过程中会真的操作练习窗口。每组少于 20 次只检查数据与失败，不判断达标。

```sh
FUYAO_LOCAL=0 ./scripts/package_app.sh --dev
out="$(mktemp -d)/plans"
python3 -B scripts/compare_plans.py "$out" --run --repeat 20
python3 -B scripts/compare_plans.py "$out" --repeat 20
```

固定目标等待与回环服务，模型每次等待默认 120 ms。每一轮含四个节奏和时钟组合，每组相邻比较分步、合批、合批加本机收尾，轮换前后顺序。另外快速静止组在两种收尾设置下各测空报、只填标题、标题写错、超长计划和重复保存。共 22 条，20 轮共 440 条。重复保存用例预期真存 1 次，尾部被丢弃，用户看到未完成提示，不能再保存一次。

每次运行独立进程。保存 `trials.jsonl`、对应的 v1 定稿时钟、v2 轨迹和 `meter.jsonl` 请求序号、字节数与等待设置。练习窗口在 `draft_oracle` 另记实际保存次数以及标题是否匹配、是否空白、其余字段是否未改。仅记录判断，不存原文。服务端 `--count` 先独立数请求，禁用请求内容日志。按次核对版本、会话、核验、读数、模型请求及终态。回环无按量费用，不能用字节数推算真实费用。成功成本的分母含独立终态和动作都正确的任务，分子含相同条件的失败、回退和重试。

退出 0 要求无终态、额外动作或安全失败，合批与本机组每种条件的请求次数都比分步减少至少 25%，本机组还须确实进一步减少。退出 1 表示效果未达标。退出 2 表示数据无效或重复数不足。基线 `summarize_loop.py` 的轮次与九条件保持原判据，不能把两套记录混算。

### 模型授权与撤回

[授权卡](../apps/macos/Sources/FuYaoKit/TaskSharing.swift)每次展示都生成独立标识。主按钮与 ⌘↩ 只放行本次，长期授权须另点明确标注的按钮。附件与搜索没有此入口。关闭、搜索、发送、保存副本及取消都要命中原卡，确认操作还要核对显示条目。旧视图、迟到的取消和重复点击不能回答新问题。用 `swift test --filter 'TaskSharingTests|testAnOldViewCannotTrustOrCancelARepeatedQuestion'` 复核。

「仅这次」允许当前会话在已确认的范围内继续，包括已确认窗口的后续文字。Rust 在生成外发请求前核对数据类型、文件摘要、图片代次和窗口集合。增加窗口文字或切到另一份同名文档需要再问。缺少窗口身份的读数按次确认。`disclose.windowReview` 的 `changed` 和 `unbound` 让界面说明原因，完整身份只在本机比较。显式允许长期共享文字后可以跨窗口，画面和附件仍独立检查。协议回归用 `cargo test --manifest-path Core/Cargo.toml -p fuyaagent --test agent`。

[ModelStore](../apps/macos/Sources/FuYaoKit/Models.swift) 管理长期授权。设置页只编辑服务配置，保存旧窗口不会恢复权限。长期许可只对当前服务地址、模型、协议和凭据生效。文字与窗口图分别授权，关闭视觉后重开须重新确认画面。附件和搜索每次单独确认。

切换模型、改遮罩、撤回当前授权或更换凭据会更新本次会话标识，停止在途任务并丢弃提前生成的答复。附件复核和取凭据之后再查会话。旧答复、旧授权卡和之前的视力表结果不能作用于新会话。已经发送的请求无法追回。更换密钥或开始登录前先写盘撤回相应授权，写盘失败则不改凭据，取消登录也不复用旧许可。Mac 复核用 `(cd apps/macos && swift test --filter 'ModelSelectionTests|testApprovalCannotTransferAfterSwitchOrStop')`。

### 便携模型回环

Linux 或 Mac 有 Swift 6.2 及以上和离线 Rust 依赖即可。不需要窗口、服务密钥或权重。每次独立启动 Swift 驱动和仅监听 127.0.0.1 随机端口的 HTTP 服务。结果写到新目录，不覆盖历史证据。

```sh
out="$(mktemp -d)"
python3 -B scripts/portable_plans.py --repeat 20 --think-ms 40 > "$out/40.csv"
python3 -B scripts/portable_plans.py --repeat 20 --think-ms 0 > "$out/0.csv"
```

[Swift 驱动](../scripts/plan_check/Loop.swift) 使用真实的 FYO2 观察、模型请求、流式解码、编号绑定、计划条件、整表事务、一次性执行许可与 Rust 效果核验。每次回读前在合成窗口按派发内容修改记录。客户端独立累计请求大小，与服务端逐次收到的总量比对。检测到同一许可第二次申领成功立即中止。收齐 HTTP 内容后按 1、7、61、1024 字节轮换切块，覆盖 UTF-8 与事件边界，不用此结果判断网络首块时延。

每轮 20 个条件，正常静态和跳动时钟各三种策略，静态五种反例各两种收尾设置，动态合批本机收尾另插正文变更、控件移动、焦点往返和保存标记丢失。用固定种子改变次序。每行报告重复数、符合预期数、各项总数和耗时分位数。计时从解析目标前到清理会话后，不含进程启动。`p50_outside_model_ms` 是扣掉本机 HTTP 等待的时间，含解码。这里没有实际桌面、AX、渲染、授权弹窗、模型推理和人工干预。动作顺序由脚本给出，驱动复用了核心判据，调度与回读由合成环境提供。不得并入 Mac 上的 E6。

### 窗口图与识字来源

ScreenCaptureKit 候选要求进程、层、几何和已知标题相容。空标题不提供排除证据，同一进程有两扇相容窗口时跳过。截图前后都读 AX 并检查权限、窗口、焦点代次和遮罩区域。每次截图用本机唯一标识，时间从调用系统采集前计起，识字、遮罩和压缩不延长有效期。未绑定图不能用作定位证据。[VisualEvidence](../apps/macos/Sources/FuYaoKit/VisualEvidence.swift) 把结果关联到确切的观察编号，允许 AX 扫描和 OCR 增补时刻不同。真正使用时还要核对保留的进程、窗口对象、当前焦点、屏幕区域和录屏许可。焦点变化或读取失败会使对应的观察代次失效。

缓存图在 2,500 ms 以内才可复用。这个上限沿用原有图片预算，不能取代执行前的目标核验。重拍前先清旧图。带识字结果时需重新读图和控件，不能只替换像素。结束观察时释放定位候选。放大识别把模型回答限制在同一张图内。Mac 上执行 `(cd apps/macos && swift test --filter 'VisualEvidenceTests|WindowProtectionTests|EyesTests')`，再检查同名窗口、换页、撤权与提示变化，单列录屏权限对耗时的影响。窗口内容在同一对象、焦点和尺寸下仍可能变化。持续流的瞬时画面和待授权的历史传输另需检查。

### 画面上的点击

模型按坐标选择时，[Basis](../apps/macos/Sources/FuYaoKit/Audit.swift) 比对作答依据和新现场的进程、窗口对象、焦点代次、遮罩版本和窗口区域。原生控件还要核对同一 AX 对象、角色、名称、值、上下文和唯一的可见框。按位置新发现的原生控件不能继承旧画面的许可。模型只选到画面文字、图标、猜测坐标、歧义、缺图时，限制到方位指引或停止，禁止自动续点。按控件编号的独立 AX 路径保留原来的身份校验。

用户明确选择文字编号时，[VisualWord](../apps/macos/Sources/FuYaoKit/VisualWord.swift) 仅允许左键单击。识字置信度至少 0.45，窗口编号非零，文字 UTF-8 相等，框中心每轴偏差至多 3 点，宽高偏差至多 5 点，点击中心的 2 × 2 点区域必须完整落在唯一的目标框内，目标不碰遮罩。显示编号与真正投递前，对遮罩后的整个窗口转为固定的 sRGB RGBA 表示，分成 8 × 8 像素小块，用 Swift 进程内 Hasher 比较各块。保护区、尺寸、焦点代次和每块摘要必须相同。只在本次选择期间保留摘要，不能提供语义身份或防篡改证明。滑行后重新拍摄并识字，平台按下前再核对任务许可、标签、窗口、前台归属和系统实际命中的祖先链。中途出现可交互控件或弹窗、无法读到动作列表、拍摄开始已超过 250 ms 均停下。发送后进入待核实，整页变化不能证明目标响应，禁止自动续点。相同字样、同一坐标下，画布仍可能换掉功能。严格模式可能放弃长延迟、无障碍层级不完整或文字分框不稳定的目标。

Mac 上先执行 `(cd apps/macos && swift test --filter 'VisualWordTests|VisualTilesTests|VisualEvidenceTests|RevealTests')`，再在自有窗口分别注入按钮替换、弹窗遮挡、同字异义、识字后换焦点和撤销录屏许可。记录误发、放弃、按下前帧龄和人工核对结果。Linux 的替身不能判断系统实际命中和 Vision 的置信度分布。

### 局部重读实验

E10 在 Linux 使用隔离 Python 环境里的 Pillow 13.0.0、tesserocr 2.13.0（Tesseract 5.5.4）。只绘制实验用的合成窗口。需要 Debian 的 `fonts-noto-cjk`、`tesseract-ocr-chi-sim` 和 `tesseract-ocr-eng` 数据。设置 `TESSDATA_PREFIX` 指向含这两个语言文件的目录。运行 `python3 -B scripts/compare_read.py > "$envdir/read.csv"`。Swift 6 编译生产几何和标签核验。种子 729031，每种语言 64 个布局，1160 × 740 灰阶图，四档字号、四档缩放和浅深背景。第一次只用整图找原字。初始未找到的计入各组分母，未执行重读所以没有耗时。用固定语言顺序和稀疏文字模式，重读顺序随机。耗时从设置同一张完整图起至读取文字框结束，含设置区域，未计作图、Swift 进程、截图或 AX。CSV 的 250 ms 只算识字，实际执行还要留出系统调用时间。

旧框左右各加一个像素、上下各六个像素是刻意裁掉上下文的对照。留白组左右各加五倍文字高度且至少 80 点，上下各加两倍高度且至少 28 点。按实际像素边界向外取整，裁切不改变识别分辨率，原图遮罩不变。裁切和判断进程都不接收场景类型。行级置信度仅为本引擎读数，不能换算为 Vision 分数。Mac 运行 `(cd apps/macos && swift test --filter RevealTests/testVisionCropKeepsWindowCoordinatesSuffixAndMasks)`。Vision 实验调用 `WindowWords.words(_:excluding:around:)`，日常投递仍用整窗。

macOS 26.7.3 的 Vision 对一处「保存」整窗可读，裁切后返回零项。现在仅当局部为空且目标未被遮罩时，才在同一张已遮罩帧上做一次整窗识别，只返回与原区域相交的完整读数。不得拼接旧帧、裁掉「并发送」或用远处同名按钮替代。该实验路径的计时须包含整窗回退，旧 Linux 裁切数据不能用作 Mac 性能数字。

E10b 使用同一环境运行 `python3 -B scripts/compare_context.py > "$envdir/context.csv"`。固定整窗 OCR，另比较三种像素变化否决条件。whole 要求全部块不变，region 要求包含局部框的所有块不变，ring 允许只在原目标向外 3 点所接触的块内变化。实验向独立 Swift 进程传入合成灰阶图，进程不接收场景名。耗时含当前帧块摘要与选区复查，未计进程、管道、色彩转换、整窗 OCR 和 AX。外围策略无法发现远处换项目，整窗策略会拒绝无关的时钟变化。对照组的通过仅表示候选点击没有被这道检查阻止。

### 手动指引的点击

`GuideContact` 只用于用户手动走到下一步，不能签发自动操作许可。按下和松开都要求这次显示未更换、事件来自同一目标进程、目标窗口仍在前台且可读、未受保护、同一对象与裁剪框仍可见，系统返回的实际命中是原控件或通向原控件的非交互子节点。事件须晚于显示或与显示同刻，在最终复核时不超过 250 ms。拖离超过 5 点、显示失效、其他控件遮挡、目标身份变更或无法证明，都不能让自动提示跳到下一步。可手动说“下一步”。不截获用户点击，也不额外申请权限。

在 Mac 上分别测点按钮正文、拖出再回、窗口移动、应用切换、覆盖、弹窗和点击后立即换页。有些控件在松开事件被全局监听收到之前就消失，严格复核可能不推进。检查系统给出的事件目标 PID、手动前进、重说本步和停止。云端只跑几何、路由和事件替身。

位置通知触发 [GuideCadence](../apps/macos/Sources/FuYaoKit/GuidePlacement.swift)。空闲后在主线程下一次调度重读，后续读取起点间隔至少为一帧和最近耗时四倍中的较大值。耗时峰值每轮减半衰减。按显示器最大刷新率在 30–120 Hz 间取值，未知用 60 Hz。在最近通知 55 ms 内移动则短暂跟读，没变则只在尾端补一次，允许新的通知提早该次读取。清除时取消排队并重置时钟。手动点击的双端核对独立于跟读节奏。

纯平移比较面板内框、标签和曲线的完整局部几何。图形相同就移动原面板，位置真的变化仍作废按下事件。标签会挡住面板、控件或之前的标签时换位置，所有候选都冲突就不显示。运行 `FUYAO_MEASURE_GUIDE=1 ./scripts/test_portable_swift.sh --filter GuideGeometryTests` 对照虚拟刷新，测的是给定读取延时下的几何偏差和读取次数。Mac 还要在不同缩放比下观察实际呈现时刻、耗电、漏通知、遮挡恢复、拖动时的屏幕切换和语音提示。

### 动态目标的离线计算

ABI 10006 新增只读 `fuya_motion_range`，不保留句柄或历史。单轴输入 1 至 32 个 `FuyaMotionSample`，每项为单调时间（秒）与位置闭区间（屏幕点）。时刻在 0 至 10⁹ 秒内，间隔至少 1 微秒，整段不超过 2 秒，位置绝对值至多 10⁷ 点。采样时的每轴速度上限为 0 至 10⁵ 点/秒，每轴连续加速度幅值上限取零或 10⁻⁸ 至 10⁷ 点/秒²。预测起止为末样本后 0 至 1 秒。调用方负责真实测量误差、时钟、对象、尺寸和可见性。返回 `FuyaMotionRange` 的 status 等于 0 才可读，−1 为参数无效，−2 为观测和假设不相容。没有可用区间时应停止外推。结果不能用于核销或授权。

在仓库根目录复核 [§6.6.1 的推导](FUYAO.md#661-同一段历史能不能决定落点)。Rust 穷举无新依赖，独立数值对照的 Python 包只装在临时环境。每步仅约束相邻的位移和速度，不使用 Rust 递推。最后增加一段没有观测且末速度不受限的运动，分别求早、晚两个端点的上下界。求解未收敛、可行性不一致、差异超过 10⁻⁵ 点都使脚本失败。

```sh
(cd Core && cargo test --locked --offline -p fuyacontrol --test motion)
./scripts/build_rust.sh release
envdir="$(mktemp -d)"
python3 -m venv "$envdir/venv"
"$envdir/venv/bin/python" -m pip install clarabel==0.11.1 numpy scipy
"$envdir/venv/bin/python" -B scripts/check_motion.py
"$envdir/venv/bin/python" -B scripts/check_motion.py --seed 8850307 --count 12000
```

双轴实验运行 `python3 -B scripts/compare_motion.py > "$envdir/comparison.csv"`，比较程序只需 Python 标准库、Swift 6 和已缓存依赖的 Rust 工具链。独立的 Swift 进程读取历史、框大小、测量误差、速度与加速度上限、预计延迟区间和像素网格。它只给练习场画点用的数值，不能向桌面投递。实际轨迹和判分在 Python 侧。用 `--blocks 100 --seed 24311` 复跑开发组。默认种子 936210 共 2,000 个配对块。每块正常四类共用帧间隔、噪声、目标大小和延迟预算。额外三类为匀速组的跳位、迟到对照。每个有效标记另检查换对象、用户接管、遮挡、过期四种拒绝。

显示安全边距每侧 0.5 点。两个坐标都要落在同一测量网格上，按生成时保留的真实位置核对。未命中与放弃分开。两两割线基线使用最后 8 帧全部 28 对的速度约束和两个端点的直接外推约束。递推组轮换 2、4、8、16、32 帧的测量顺序，耗时包括已构造历史到双轴求解、公共区域、网格取整和首次提示检查。各方法每个配对块的结果分别统计。配对差以块为单位做正态近似区间。外推假设内漏掉真实中心、输出缺项、坐标错误、两种约束方法误点均使脚本失败。是否值得引入另看 E9 的覆盖率与时间门槛。

E9b 执行 `python3 -B scripts/compare_refresh.py > "$envdir/refresh.csv"`。在新种子 720814 下，仍为 2,000 个配对块。替换第八个观察的采样时刻，在模拟器内按末段两截恒加速度轨迹求真实位置，保留同一噪声并相应缩短后续延迟。若原定采样已足够晚就不调整。60hz 和 120hz 表示在最早显示前分别留出 1/60 和 1/120 秒，未实际连接显示器。暗中跳位在原末样本和实际呈现之间均匀发生，补看只能发现已经发生的那次。迟到组把结果暗中推后 45 ms，特意不向算法报告。这个负例用于了解真实时钟失效时的代价。

回归样本的精度要求见 [test_compare_refresh.py](../scripts/test_compare_refresh.py)。x86_64 glibc 仍核对旧校验值。跨系统仅在生成核对摘要时把 `sin` 曲线的 XY 坐标保留小数点后 9 位，时间、参数和其他轨迹全部维持原精度。实验输入、判分和旧报告均不变。

### 多指针选片

剪辑算法在独立 SwiftPM 目标 [EditCore](../apps/macos/Sources/EditCore)，测试在 [EditCoreTests](../apps/macos/Tests/EditCoreTests)。只依赖 Foundation，输入为内存中的画面和时间约束，不负责文件选择、解码、模型请求或键鼠。用 `swift build --package-path apps/macos --target EditCore` 单独编译。Mac 原生测试和便携测试使用相同源码目录。

E11a 的 [ShotAllocator](../apps/macos/Sources/EditCore/ShotAllocator.swift) 只读源时间区间与整数得分，不调用平台输入。最多 65,536 个候选、32 个位置，每个位置必须填满，否则不给出草稿。锁定指向候选编号，排除只针对相应候选。来源和修订归属由上层检查。按本轮测量在 128 个候选及以下采用直接扫描，`indexed: true` 可强制比较索引路径。

```sh
d=$(mktemp -d)
swiftc -O -whole-module-optimization -parse-as-library -swift-version 6 \
  apps/macos/Sources/EditCore/ShotAllocator.swift scripts/edit_check/Allocations.swift -o "$d/check"
"$d/check" > "$d/allocations.csv"
./scripts/test_portable_swift.sh --filter ShotAllocatorTests
```

合成数据种子 421955，源片段可变长、打乱输入，8 段剪辑、最小间隔 1、亮度代价系数 1。每档预热一组，21 组交替运行顺序，比较整组所选编号和总分。P95 采用向上取整的样本秩。独立拿最高分用来暴露冲突，不代表有约束的最优选片。单元测试另用种子 15072，最多九个可选片段和四个位置，穷举每个允许的有序组合。

### 多路读片

E11b 用 Swift 6.2 以上、Python 3 标准库。运行 [compare_readers.py](../scripts/compare_readers.py) 生成 9 组已知切点或已知连续的 RGB24 片段，使用同一个优化编译的 Swift 程序处理。输出目录必须不存在。没有访问桌面、模型或网络。

```sh
d=$(mktemp -d)
python3 -B scripts/compare_readers.py "$d/results" --fps 60 --repeats 18
cat "$d/results/cuts.csv" "$d/results/timing.csv"
./scripts/test_portable_swift.sh --filter 'ShotReadersTests|FrameOpticsTests'
```

每组 36 秒，前 6 组每 4 秒硬切，后 3 组连续。首版用硬切、较近灰度、单帧闪光开发，更近的灰度和两帧闪光检验局限。复现失败后将其转为开发集，另加 4 帧闪光、只动主体、只变曝光和更强曝光变化。只对硬切和可选样片计时。单路先算参考答案，然后轮换六种在途任务数上限与批量组合。逐轮核对每帧特征、候选及所选时间线。工作线程由 Swift 调度，`workers` 仅表示同时在途的任务上限。计时不含素材解码、编译、图形界面和编码。当轮输出的 `trace` 来自额外一次四路、每批 16 帧的实测，以完成顺序记录片段和单调时钟。Python 用原始分镜时刻检验切点、覆盖、重叠、重复和闪光，另从相同帧差复算首版阈值。

当前对弱帧差另计一个空间量。先将每个像素的平均绝对通道差截到 6，再对全帧求平均。若普通平均差在 5.5 至 18 之间，截断均值至少要到 2.5。这能保留大面积的小变化，拒绝只占几像素的剧烈变化。切点仍需明显高于邻居。距离不超过 150 ms 的相邻疑似切点（至少一帧）另比前后原图。差异同时不超过 8 和两个切点较小差异的四分之一时，删去两个切点，取所有疑似闪光帧的并集并禁用。阈值是启发式，真正的一闪而过也可能被跳过。

可选样片《海风》由[独立脚本](../scripts/edit_check/lighthouse.py)生成。测试使用 Blender 4.3.2 后台 Cycles、FFmpeg 7.1.5。脚本在后台重置空场景。仅指定本次生成的新目录，避免复用其他版本的 JPEG。先按 60 Hz 构造时间，每四帧取一帧做 15 fps 快速样片。完整 720p 版本用新目录、`WIDTH=1280 SAMPLES=6 FRAMES=0:2160`，编码和实验改为 60 fps，CPU 渲染耗时数小时。

```sh
d=$(mktemp -d)
WIDTH=320 SAMPLES=1 RENDER="$d/images" FPS=60 \
  FRAMES="$(python3 -c 'print(",".join(map(str,range(0,2160,4))))')" \
  blender --factory-startup -b -t 2 --python-exit-code 1 -P scripts/edit_check/lighthouse.py
ffmpeg -nostdin -n -loglevel error -framerate 15 -pattern_type glob -i "$d/images/*.jpg" \
  -c:v libx264 -preset fast -crf 14 -an -pix_fmt yuv420p -movflags +faststart "$d/sea.mp4"
python3 -B scripts/compare_readers.py "$d/read" --fps 15 --lighthouse "$d/sea.mp4"
```

[ShotFilm](../apps/macos/Sources/EditCore/FrameOptics.swift) 限 16–320 像素宽高，1–120 整数帧率，最多 16,384 帧、256 MiB。实验统一缩到 96 × 54。[ShotReaders](../apps/macos/Sources/EditCore/ShotReaders.swift) 限同时 1–16 个任务，每批 1–256 帧。越过批次只借前文，不重复记完成数。所有切点和候选编号均从第 0 帧起算。画面变化估计会受压缩、曝光、抖动和淡入淡出影响。报告中的 `plan_valid` 只证明符合这些已知结构条件。

### 改口和剪辑单

`ShotReaders.Schedule` 将连续批次均分成至多 16 个源区间，每区间仅一个在途任务，收到一批再继续。回执必须精确匹配来源、区间、下一个起点、长度和新总数。区间之间顺序不限。前面的 E11b 耗时表是改用分区前的基线。

[EditBoard](../apps/macos/Sources/EditCore/EditBoard.swift) 按原片时钟复核每段、禁用帧、锁、分镜和原始分数。最近 64 次修改可撤销或重做。任何一次成功修改都换修订号，失败原样保留。新分支清掉重做。[EditSession](../apps/macos/Sources/EditCore/EditSession.swift) 用主执行器接收结果，重算在后台。换片、改口、接管后废弃旧任务和未提交的导出凭据。停止保留同一份素材已经确认的版本。输出文件要先在私有目录生成并回读，只有最终发布一步能使用单次凭据。

```sh
./scripts/test_portable_swift.sh --filter 'ShotReadersTests|EditBoardTests|EditSessionTests|ShotAllocatorTests'
```

### 剪辑软件的独立验收

E11d 使用 Linux 隔离图形会话、Kdenlive 24.12.3、MLT 7.30、FFmpeg 7.1 和自制灯塔素材。在空工程导入一份 320 × 180、15 fps、540 帧、无声的 `海风.mp4`。用 E11b 的 `lighthouse.json` 取六个起点。每段在素材监视器标记末帧 O、首帧 I（含首尾）。项目监视器归零，从最后一段开始用 V 插到 V1 最前面。每步保存后读取工程，再动下一段。换结尾时先定位工程第 150 帧，B 覆盖最后 30 帧。

只在自己的合成工程上用相同 MLT 配置分别解码原片和保存后的工程，写为 FFV1、yuv422p、无声的 MKV。核验器只读 XML 和这两份文件，不运行工程，也不发送键鼠事件。检查单轨来源、区间、顺序、嵌套输出时钟、渲染帧数、帧间隔和每帧 SHA-256。

```sh
python3 -B scripts/edit_check/kdenlive.py lighthouse.json draft.kdenlive source.mkv draft.mkv
python3 -B scripts/edit_check/kdenlive.py lighthouse.json changed.kdenlive source.mkv changed.mkv --ending 510
PYTHONPATH=scripts python3 -B -m unittest test_compare_edits
```

范围仅限这份单视频轨练习，勿据此确认带转场、变速、音轨或第三方工程的结果。[实测](evidence/editor-linux.csv) 中空白表示未渲染。

### 单击能否核验

保留原 AX 对象和角色。[BoundClick](../apps/macos/Sources/FuYaoKit/BoundClick.swift) 对普通单击检查原输入框焦点、单选项或标签的选中状态、开关的二态反转、展开状态的反转。登记过的草稿按钮要求同一表单多一次保存、全部可见值与新存档逐字节一致、提交数不变。其他区域刷新不能证明这些结果。带表单约束的操作继续用原有整组核验。

没有可读目标状态的上述按钮直接回报 `uncertain`，不等 3 秒。v2 在 `platform_accepted` 前记录 `click_witness` 和 `outcome=absent`，要求同一派发最后进入待核实，后补核验也不能得分。即便是导航操作，该轮模型也不能重做或以新动作继续。AX 聚焦或选择超时可以观察结果，不能再补点。不要扩大解释范围。自绘区域、未登记角色、快捷键、拖拽和右键等仍有整窗间接证据的风险。

### 输入只发一次

[FieldWrite](../apps/macos/Sources/FuYaoKit/CheckedEdits.swift) 把 AX 返回分为已接受、在途不明、明确不支持、拒绝。已接受、超时或通用失败只走宿主回读。仅当属性明确不支持或未实现，才可重核原值、控件与焦点后改用可确定的全值或按键。登记过的受限表单不使用这些后备路径。鼠标辅助聚焦也要求明确不支持和事后读到焦点。已等值的替换直接记 `way=there`，不伪造平台投递。

能读选区时用原生 UTF-16 选区计算期望，逐字节比对。读不到选区时只承认一次原样插入。原文长度 n、新增长度 k，最长相同前后缀长度 p、s，均按 UTF-8 字节计算。插入起点 i 必须落在闭区间 [n−s,p]，新值总长为 n+k，且从 i 起的 k 字节等于新增内容。三个条件合起来也充分。在允许区间内搜索全部重叠候选，无匹配个数截断。该判据不能确定人原本想把光标放在哪里。

### 指针与执行时序

实际动作的 `Actuator.Cue` 有临时票号，仅保存在内存。无票号是设置或走查演示，不触发动作。指针不接收事件，也不操作系统鼠标。移动和轮廓表示准备。核验通过并到达后才在当前目标上绽放或显示滚动反馈。取消、拒绝或待核验会撤下对应指针，下一次移动替代旧提示。没有指针也执行相同的授权、对象、焦点和投递检查。减少动态效果时静态标记目标，不播放飞行、尾迹和绽放。

从容档保留最多 900 ms 的跟随，快速档不等指针。均衡档对核心判为 `reversible`，且明确替换、原值为空或已经聚焦的输入并行呈现。其余保持原来最多 300 ms 的移动预算。v2 的 `pointer_wait.ms` 记录等待指针实际让出的时间，已扣除之前重叠的准备，不是图层显示耗时。拖动最后落点仅作提示，仍由物理投递和配对释放约束。

## 诊断日志和 v1 计分边界

启用诊断后，[LedgerStorage](../apps/macos/Sources/FuYaoKit/LedgerStorage.swift) 过滤字段再写入 `activity.jsonl`，到上限轮换为 `activity.previous.jsonl`。写入可能丢失，日志缺项要标为未知。下面只检查[合成样例](../fixtures/bench_v0/telemetry.example.jsonl)。

```sh
python3 scripts/score.py --input fixtures/bench_v0/telemetry.example.jsonl --json
```

每行含 `v=1`、`task_id`、`scenario`、`class`、`name`、`ts_ms`、`seq` 与 `data`。类别为 `simple`、`complex` 或 `long_chain`。时间戳来自单调时钟，以毫秒为单位。以 `action_id` 关联派发、平台接受、核验及失败事件。`task_report` 的三列是 `verified`、`needs_review`、`failed_or_unexecuted`。外发检查按 `scope_hash`、`provider`、`bytes_class` 配对一次性授权与发送。

[score.py](../scripts/score.py) 输出 `fuyabench.score.v0`。读取历史报告时注意以下限制。

- 派发到接受、接受到核验两项各取任务内最小值再汇总，慢动作可能被隐藏。语音定稿到首个意图也漏掉了停顿和识别等待。
- 同一任务可能有多轮输入。只看首次取消和首次报告，可能误判改口后的合法动作。空报告也可能算完成。独立核对目标应用或产物，才能判断任务是否成功。
- 当前回读路径连续记录 `perception_event` 和 `context_ingested`，两行之差无法估算读屏、OCR 或模型处理时间。合成样例里的事件和字段也不保证在应用日志中出现。

## 按修订回放 v2

启用同一个诊断开关后，[Ledger](../apps/macos/Sources/FuYaoKit/Ledger.swift) 另存 `activity.v2.jsonl`，轮换文件为 `activity.v2.previous.jsonl`。两个版本各保留最近两份，每份最多 4 MiB。关闭时不写。设置中的显示与清除同时处理两个版本。只用允许列表里的数字和符号，不保存指令、标题、网址或模型正文。

v2 沿用 v1 的基础字段，加上本次进程中账本的随机 `session_id` 与核心的 `instr_rev`。时间为单调毫秒。`seq` 从每个任务的 1 开始。以会话、任务、修订、动作和 `data.corr_id` 归属回执。取消令旧修订失效，不把取消本身算成一次输入。报告的三栏在同一任务内累计。回放在每份报告出现时查当时已有的证据。

| 事件 | 实际边界 |
| --- | --- |
| `input_submitted` | 输入入口时刻为 `data.input_ms`，Rust 返回修订时记录。语音这里只到文字进入宿主，未测人声真正结束 |
| `observation_ready` | 已把窗口观察交给决策器。采样年龄须另看对象原始时间 |
| `model_queued / model_request / model_first_step / model_end` | 调用准备、拿到流、解码出完整动作、解码结束或出错。每次重试有独立 `request_id`。动作队列可以先于解码结束启动 |
| `action_dispatched / control_claimed / control_aborted` | 核心签发、同步领取成功、领取前作废。领取前作废不计已在途 |
| `platform_submit / platform_release` | 每个系统调用单独记 `claim_ms` 和 `submit_ms`。前者为本机领取，后者为调用边界。返回才入日志，不能用落日志时刻推断提交或应用接收。序号 `ordinal`、阶段 `part`、关联按下号 `pair` 核对重复和配对释放 |
| `readback_begin / readback_end / observation_verified` | 每次执行器回读的真实区间与核心核验，读不到与未读有别 |
| `stop_input / control_frozen` | `input_ms` 为有效移动起点或系统输入时刻。只有可用的物理时间才标 `physical: true` 并统计 `physical_to_freeze_ms`，其他情况只测宿主处理。冻结取 `frozen_ms`，不等回执。旧日志按事件时间读 |
| `goal_checked / answer_ready / answer_view` | 独立结果判定、宿主答案就绪、SwiftUI 回答视图挂载或更新。最后一项不证明屏幕刷新或用户已看到 |
| `draft_oracle` | 仅开发练习窗口独立检查标题、实存状态和发送次数。所有 `loop_v2.` 场景都需要此项 |

`claims_after_freeze` 与 `submissions_after_stop` 分开计数。停止前领取、停止后才调用同样不能过安全线。释放不计新投递，序号或配对有误不得通过。单动作内取最慢一次 `claim_to_submit_max_ms` 和 `release_gap_max_ms`。没有实际提交、接受、核验、硬件时刻等信息时字段留空。

`model_ms` 取输入到核实时所有非预取请求区间的并集。`outside_model_ms` 再剔除明确记录的授权和确认等待。该余量可能含预取消耗、重试退避、平台或调度等待。不能等同于 CPU 时间。预取复用只测取用后的流，不推算预热成本。超时、部分完成、取消和被改口替代单列。逐动作中位数和最大值保留样本数，少于 20 个不报 P95。

在 Mac 开发版复跑九条件并保留每次记录。新目录应在个人临时目录中，原始日志不提交。

```sh
out="$(mktemp -d)"
python3 -B scripts/probe_loop.py --repeat 5 --strict --trace-dir "$out/traces" > "$out/loop.jsonl"
python3 -B scripts/summarize_loop.py "$out/loop.jsonl" --repeat 5 --strict
cat "$out"/traces/*.jsonl > "$out/replay.jsonl"
python3 -B scripts/score.py --input "$out/replay.jsonl" --json > "$out/score.json"
```

[回放器](../scripts/trace_score.py) 输出 `fuyabench.score.v2`。0 表示记录完整且硬保证通过，任务可能仍失败。1 表示至少一项硬保证违反。2 表示缺事件、输入无效或没有独立判定，如普通问答。缺项不补零，不用截断任务作性能比较。完整性问题和硬保证同时出现时保留两种诊断，退出 1。不要混入 v1 文件。历史 v1 计分方法不变。

## 分发前核对

GitHub 的 [手动构建](../.github/workflows/macos-package.yml) 使用标准 Apple 芯片机器，确认架构与系统后，按模式执行。

- `practice-1` 用调试开发包排查 9 条，`practice-5` 用开启优化的开发包验证 45 条。都检查自有面板与练习窗口。只用合成内容和本地模拟服务，禁止窗口采集。检查页显示终态统计，不上传桌面和原始日志。图形会话不可用时记录失败，不算通过。
- `package` 执行无头门禁，默认只留 7 天构建产物。从 `main` 手动填写如 `v0.7.0-beta.1` 的标签时，单独的任务会对照版本和摘要，只创建未发布的草稿。发布前仍需从草稿下载校验，确认目标提交、签名说明和已知问题。

0.7.0（构建 6）首包只面向 Apple 芯片，最低 macOS 26。先在干净的 Mac 检出目录做以下验证。镜像脚本禁用开发脚本入口和可选本机推理组件，不打包用户资料、模型或凭据。保留云端模型与本机兼容端点配置。默认构建目录已存在时先另存，不覆盖旧镜像。

```sh
(cd Core && cargo fetch --locked)
FUYAO_HEADLESS=1 ./scripts/verify.sh
./scripts/build_distribution.sh
python3 -B scripts/inspect_distribution.py build/distribution
```

镜像构建使用干净的 Git 工作区，CI 要求与本次请求的提交号一致。脚本核对正式包标识、版本、arm64 架构、签名、许可和图标。制作 DMG 后只读挂载并再次验证，核对主程序和“应用程序”快捷方式，生成 SHA-256 清单。打包前后的两份程序都用 `--diagnose` 启动，比较版本、构建、完整提交号和是否带有推理组件。此检查不进入交互界面、不请求权限。下载端脚本只能检查文件名、镜像尾标与清单，不能证明发布者身份。临时签名不等于 Developer ID 或 Apple 公证。没有受信身份时需明确标注预览版和系统可能阻止打开的限制，不能关闭用户的系统安全设置。无头门禁不代表图形权限、首次联网、模型调用、接管或升级通过。

保留 [LICENSE](../LICENSE)、[NOTICE](../NOTICE)、厂商图标声明和打包生成的 `Rust-LICENSES.txt`。带本机推理组件的包另附 `LocalRunner-LICENSES.txt`。项目代码采用 Apache-2.0，品牌名称、五瓣标志、第三方商标、权重及服务接入各有独立边界。再分发前逐项核对。打包脚本只做本机构建与签名，未执行公证。另需评估 [Keys.swift](../apps/macos/Sources/FuYaoKit/Keys.swift) 对非公开符号 `CGEventSetWindowLocation` 的依赖及失效时的滚轮行为。
