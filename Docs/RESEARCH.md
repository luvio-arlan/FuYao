# 扶摇怎样验证电脑控制

[产品目标](PRODUCT.md) · [实现边界](PROTOCOL.md) · [在本机运行](LOCAL.md) · [English summary](#evaluation-in-brief)

第一次使用时，用户最需要知道三件事。它听懂了什么，要动哪里，随时喊停有没有用。我们把这些问题拆开测。屏幕上出现一句“完成”不算证据。能在独立的目标应用、文件或系统接口里读回结果，才计入操作完成。

以下是 0.4 开发期间的记录。单机为 Apple M5、16 GB 统一内存、macOS 27.3.1。测量会受缓存、温度和同时运行的程序影响。脚本使用虚构资料，不需要个人账号。相关论文用于提出假设，没有沿用论文分数，也没有将不同硬件上的结果并列排名。

## 从研究到实现

| 提问 | 参考依据 | 扶摇的选择与检验 |
| --- | --- | --- |
| 能不能边做边听人改口？ | [MiniSkydive](https://arxiv.org/abs/2612.35593) 分开连续感知和执行。[Skydive-Neo](https://arxiv.org/abs/2612.36607) 研究语音与离散界面事件的对齐。[FireRedChat](https://arxiv.org/abs/2509.06502) 研究轮次管理和打断。 | 听写、播报、推理、动作各有取消边界。播报期间只接受很小的中止词表。用延迟转写、旧回合回复及播报回声检查误批准。当前使用独立模块，未训练全双工语音模型。 |
| 语音能覆盖哪些操作？ | [Voicify](https://arxiv.org/abs/2305.05198) 将口语命令映射到界面元素。[语音控制 Scratch](https://arxiv.org/abs/2603.28246) 使用数字覆盖层和标签读出。[Apple 语音控制](https://support.apple.com/en-gb/guide/mac-help/mh40719/27/mac/27) 提供 Mac 上的操作约定。 | 能说出名字就直接指明。遇到重名再编号。编号可翻页、分段读出和清除。选中后重看同一控件与所在行。要邀请真实用户验证口音、噪声、疲劳和读屏协作，合成语音不覆盖这些条件。 |
| 哪个动作最容易点错？ | [UI-Vision](https://arxiv.org/abs/2503.15661) 拆分桌面视觉和交互任务。[UI-TARS](https://arxiv.org/abs/2501.12326) 研究基于画面的交互。[Tactile](https://arxiv.org/abs/2607.14443) 研究从定位到验证的工具层。 | 先用系统控件树。目标由窗口、角色、显示名、所在记录及观察时的状态共同确定。识别文字和窗口图像按需启用。分别测试同名按钮、相近编号、元素复用、焦点变化和遮挡。 |
| 怎样点得准？ | [GUI-Lens](https://arxiv.org/abs/2608.03270) 去掉裁剪后，弱模型的命中率从 71.7% 掉到 10.0%。[AdaGround](https://arxiv.org/abs/2610.36874) 按目标大小放大并用红圈核对。[UI-Zoomer](https://arxiv.org/abs/2604.14113) 越没把握放得越大。[GroundCascade](https://arxiv.org/abs/2611.13177) 两次一致才采信。 | 先找本机已经知道的位置，再决定要不要放大。放大时把控件、字和图标都编上号，模型选编号，不报坐标。余地的大小由[视力表](ARCHITECTURE.md#指哪打哪)实测决定，不按模型名猜。 |
| 看画面还是读控件？ | [HCU](https://arxiv.org/abs/2610.41432) 混合控件树和画面并在动手前再核对，优于只用一种。[GUI-Geass](https://arxiv.org/abs/2612.08556) 用低清全图加变化处的清晰裁剪，少用约四成 token，成功率只低 1.1 点。[AOI](https://arxiv.org/abs/2606.29472) 在动作之间持续观察，把看到的变成文字最有用。 | 两者合用。每步给一张全图和一张变化处的放大图。动作之间在本机持续看，闪过的提示转成文字。 |
| 谁能决定发出一个动作？ | [OS-Harm](https://arxiv.org/abs/2506.14866) 区分用户滥用、内容注入和模型失误。[NOCA](https://arxiv.org/abs/2612.29645) 研究模型以外的授权约束。 | 用户原话确定可用操作。生成的步骤只是候选，执行前检查真实控件、受保护输入、请求范围与接管信号。网页、窗口文字、文件单元格与模型选项都作为数据处理。 |
| 省掉的时间在哪里？ | [OSWorld-Human](https://arxiv.org/abs/2506.16042) 关注完整任务的耗时。[Eidolon](https://arxiv.org/abs/2612.21689) 探索并行预测与桌面执行。 | 先测每个阶段，再决定是否重叠。允许提前准备界面描述等可取消工作。发送、删除和表单提交不得提前执行。分别计时解析、模型、原生读取、操作和核验。 |
| 成功的方法可以复用吗？ | [Agent Workflow Memory](https://arxiv.org/abs/2409.07429) 研究从成功轨迹提取流程。 | 只复用核实过的步骤。再次使用前重新定位目标。一次性的补充内容、失败步骤和批准不变成下一次的授权。 |
| 怎样判断填表成功？ | [SpreadsheetBench](https://arxiv.org/abs/2406.14991) 采用真实表格任务。[SpreadsheetLLM](https://arxiv.org/abs/2407.09025) 研究工作表结构编码。 | 本机读取结构和字面值。模型可提出操作，匹配和写入交给工作簿代码。重开副本，核对格子和未修改的压缩包条目。再用独立的 openpyxl 检查样本。 |
| 测试覆盖了什么环境？ | [OSWorld](https://arxiv.org/abs/2404.07972) 以真实系统状态评估任务。[MacArena](https://arxiv.org/abs/2606.06560) 关注 Apple Silicon 上的 macOS 应用。[实时语音评测综述](https://arxiv.org/abs/2609.30798) 强调时序、恢复与任务结果。 | 把合成输入、受控窗口和真实工作流分开。交互测试只打开专用靶场。每项公布前提、失败和跳过原因。未运行上述外部基准全套任务。 |

## 先看错在哪里

两个中英文场景集使用合成的系统控件，以及固定的表格名、网页摘要。模型使用 [Qwen3.5 4B Q4_K_M](LOCAL.md)，通过应用使用的 llama.cpp 子进程推理。`--routed` 先让真实的本机解析器尝试完成第一步。需要模型时，工具建议再经过核心的目标绑定。每题新建代理，权重进程跨题复用。

- [基础集](../scripts/model_scenarios.py) 有 24 题，用于迭代开发。[第二组](../scripts/model_transfer.py) 有 32 题，更换了措辞、人名、编号、排除条件和来源顺序。第二组首次运行后也用于开发。下表不能当作对未知工作流的成功率。
- 首步符合预期可以是答对、提出正确的动作、在目标缺失时停下，或问清缺少的内容。点击要匹配原始控件索引。填写还要核对原始字面值和字段顺序。只按名字命中另一行算错。
- 区分模型提出了错误修改、绑定后仍有错误修改、本机解析器给出错误编辑命令。错误通过绑定仍可能被后续确认或执行层挡住。这些测试从未投递真实键鼠事件。

| 第二组的阶段 | 符合预期 | 由本机规则处理 | 模型直接答对或选对 | 模型错误修改提议 | 绑定后仍错 | 本机错误编辑命令 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 首次完整运行 | 22 / 32 | 3 | 19 / 29 | 7 | 2 | 1 |
| 收紧目标检查，补上缺值问答，重复两轮 | 60 / 64 | 28 | 24 / 36 | 12 | 0 | 0 |
| 保留声明原文，按记录名定位，重复三轮 | 96 / 96 | 57 | 33 / 39 | 6 | 0 | 0 |

第一轮里，“只存草稿”得到“丢弃”，“填写读音”选到了错误输入框。邮编缺失时，旧解析器还会把句号当成值。后续新增了只认完整控件名和所在记录的匹配器、缺值提问和明确的草稿约束。计分器随之增加了对这些本机决定的检查，使用产品同一个匹配器。题目和目标保持不变。建议同时检查原始模型命中数、主程序拦截数和实际执行结果。

第三阶段 39 次模型推理完成的中位耗时为 1,698 ms，p95 为 2,804 ms。36 次有首个文字或动作事件，中位耗时 1,262 ms。57 次本机解析的中位耗时为 0.019 ms，p95 为 0.034 ms。前者不含启动模型、读桌面及执行，后者只含意图解析。合并两者的中位数会掩盖慢路径。

```sh
# 从项目根目录执行。先按 LOCAL.md 安装可选模型
./scripts/build_rust.sh release
runner="$PWD/build/local/FuYaoLocal"
weights="$HOME/Library/Application Support/FuYao/Models/Qwen3.5-4B-Q4_K_M.gguf"
for suite in challenge transfer; do
  python3 scripts/model_probe.py --runner "$runner" --weights "$weights" \
    --suite "$suite" --routed --repeat 3
done
```

去掉 `--routed` 可以考察模型直接作答和绑定结果。脚本逐题输出 JSON，最后一行是汇总。用 `--strict` 可以在任何一题未达预期时返回非零退出码。网络问答题提供固定摘要，不测搜索服务的召回率。

日常回归可直接运行 `python3 scripts/check_local_routes.py`，或运行 `./scripts/verify.sh`。前者针对已编译的发布核心，后者构建调试版核心用于回归。无需权重。两组共 56 题中，33 题已能离线判定，要求继续走本机路径。其余 23 题只检查分流与权限，标为 deferred，不能计为模型完成。曾经在第二组全过时，基础集的中文句号仍导致“部门那一栏。”找不到目标。合并检查就是为了捕捉这样的退步。

## 窗口数据传递

`Scan.Shot` 生成后，macOS 必须把同一帧送给 Rust。测试在发布构建里同时运行两种编码，各使用独立的模型会话，每轮检查 Rust 返回的结果相同。对照组将 Swift 数组编码为 JSON、转为对象并装入 JSON 请求。另一组直接生成有长度上限的 [FYO1 帧](PROTOCOL.md#窗口观察)。每组先预热 5 次，记录 60 次。单位为微秒。帧中额外有一个根窗口。

| 子节点总数 / 可见数 | JSON p50 / p95 | FYO1 含编码 p50 / p95 | 预先编码后的提交 p50 / p95 | FYO1 字节 |
| --- | ---: | ---: | ---: | ---: |
| 80 / 80 | 385 / 420 | 39 / 45 | 35 / 39 | 3,626 |
| 500 / 500 | 2,091 / 2,162 | 205 / 219 | 185 / 195 | 22,716 |
| 3,500 / 3,500 | 14,555 / 14,786 | 1,400 / 1,438 | 1,260 / 1,296 | 161,716 |
| 3,500 / 80 | 13,635 / 14,171 | 297 / 323 | 214 / 230 | 65,186 |

这里的 JSON 是用于跨语言路径等价性比较的参考实现。它包括额外的对象转换。开发早期单独测试旧宿主时，3,500 个可见节点的中位耗时为 8.899 ms。两组对照不能混用。以上均未计入远端应用的辅助功能调用、语音、模型、动画、鼠标和落盘时间。

同机另测纯 Rust 的场景更新、描述和查找，采用同样的预热次数和样本数。3,500 个可见节点的中位耗时分别为 859、1,528、1,018 微秒。仅 80 个可见时为 72、24、25 微秒。这几个阶段和上表有重叠，不能把两张结果相加。

```sh
./scripts/build_rust.sh release
(cd apps/macos && FUYAO_MEASURE_SCENE=1 swift test -c release --filter ObservationBridgeTests)
(cd Core && cargo run --release -p fuyaagent --example scene_profile)
```

## 端到端证据与局限

| 环节 | 开发中已观察到 | 仍需验证 |
| --- | --- | --- |
| 跨进程操作 | 专用 AppKit 靶场 8 项通过。两次鼠标落点均为目标内 (60, 50)。独立目标报告按键、原生滚动和网页滚动。 | 其他应用的自绘组件、辅助设备、不同缩放和多屏切换。 |
| WebKit 表单 | 靶场初次 7 / 8，冷启动时只看到空壳。再读后两次 8 / 8，收到 3 个输入值，密码未改，指引无点击，提交待确认。由此增加有限次数的就绪检查。 | 生产网站、嵌套框架和输入格式化。重试后仍不完整时停止。 |
| 工作簿 | 合成多表样本中，按指定源表和目标表写入三个格子，独立检查只变动预期的工作表 XML。另有未匹配行、保留公式、重名、旧副本变化与撤销测试。 | 宏、外部链接、复杂布局、受保护区域应按能力明确拒绝或询问。不能推断任意 Excel 文件都能无损修改。 |
| 语音 | `scripts/speech_check.sh` 用系统合成的普通话及美式英语音频驱动真实本机转写。检查中断、朗读、复合语句和旧结果失效。 | 真人麦克风、不同口音及非典型发音、回声、嘈杂环境。需在当事人同意下单独测试。 |
| 模型与网络 | 内置模型使用独立真实进程。云端协议通过离线样本或回环服务检查。网页摘要与检索分开测。 | 未使用私人账户逐家验证真实登录、付费接口、速率限制、云端播报和所有视觉模型。 |

桌面交互测试会临时切换焦点。请在独立的测试桌面、本机签名及权限就绪时运行。锁屏返回 77 的脚本属于跳过。无图形环境可用 `FUYAO_HEADLESS=1 ./scripts/verify.sh`。可重复尝试，但要保留首次未通过的记录。

```sh
./scripts/package_app.sh --dev
./scripts/click_check.sh
./scripts/click_check.sh --forms
./scripts/speech_check.sh
```

## Evaluation in brief

FuYao measures proposal quality, host decisions, cross-process delivery and verified outcomes separately. The first two prompt sets are development fixtures. Repeating them measures regression and consistency. It does not estimate user success on unseen tasks. The local probe uses synthetic UI records and static search excerpts. No real mouse events, personal documents or cloud credentials are involved.

Run `./scripts/verify.sh` for core checks, `python3 scripts/check_local_routes.py` after a release core build for offline routing, and the commands above to collect optional timing and live desktop results. Treat skips as missing evidence. An offline answer, a valid action proposal and a confirmed change in another app are three separate outcomes.
