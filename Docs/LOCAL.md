# 在自己的 Mac 上运行模型

[English instructions](#running-on-your-own-mac) · [使用说明](../README.md) · [评测边界](RESEARCH.md)

扶摇有三种本机用法。打开应用、点名控件、显示编号、填明确的栏位或按同一列匹配两张表，都能走本机指令。自然语言问答和多步规划可以选应用内运行的 Qwen，也可以连接自己管理的推理服务。切换模型会清空模型的对话上下文。

## 在应用里安装

1. 打开「设置 → 模型 → Qwen3.5 4B」。键盘可按 ⇧⌘M 进入模型页。
2. 选择「下载并使用」。已经有相同版次的文件可用「导入已有文件」。导入只操作副本，保留你选中的文件。
3. 说“我现在用的是什么模型？”核对。之后随时可说“使用本机模型”或“仅使用本机指令”。

需要带本机推理组件的构建。首选 Apple Silicon，实测机为 16 GB 统一内存。模型文件占约 3.03 GB，安装时请留出至少 4 GB 空间。可用内存很少时可以只运行本机指令。没有下载、校验失败或进程中断时，扶摇不会自行切换到云端。

| 资产 | 核对值 |
| --- | --- |
| 权重 | [ggml-org/Qwen3.5-4B-GGUF](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF) 的 [Qwen3.5-4B-Q4_K_M.gguf](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/blob/main/Qwen3.5-4B-Q4_K_M.gguf) |
| 版本 | `8d43d974efc48399cb58957ad49c8b26bf5a109c` |
| 字节 | 3,032,091,584 |
| SHA-256 | `217002fa8008ef4fc6d548353a3aebef055a96e6ff8e0e2c0953ef8254a89c14` |
| 本机位置 | `~/Library/Application Support/FuYao/Models/Qwen3.5-4B-Q4_K_M.gguf` |
| 许可 | 模型卡标注 Apache 2.0。分发时应核对模型的独立许可及声明。应用包不含权重。 |

「移除本机模型」会在校验后将扶摇管理的那一份移至废纸篓。丢失或损坏的文件可以重新导入。网络下载使用临时会话，不携带账户或 API 密钥。只允许 Hugging Face 的 HTTPS 下载地址及其数据域名。网络不可用时从其他设备复制上表指定文件即可。

## 什么会留在本机

- 内置模型只接收文字、结构化控件和允许使用的材料片段。它没有视觉投影器。需要读画布时，可以说“识别窗口文字”在本机用 Vision 识别，或显式选用能看图的模型。
- 推理在独立进程中按需启动，输入输出走应用私有管道。没有监听端口，不需要 Python，不读云端模型密钥。空闲两分钟后释放模型。第一次使用可能需要几秒。
- 麦克风听写由 macOS 在本机完成。默认播报使用系统声音。联网搜索、首次下载模型、登录账户或使用在线服务仍需要网络。直接要求朗读选中内容和完整回答使用系统语音。
- 仅在本机监听的第三方服务也可能转发请求。连接前请核对它的配置、日志和数据去向。用不熟悉的模型时，先在示例窗口和副本上测试。

## 编译

需要 macOS 26 或更新系统、支持 Swift 6.2 的 Xcode、Rust 工具链和 Git。编译可选组件还需要 CMake 3.24 以上版本。Ninja 可选。推理源码固定在 [llama.cpp v1.3.0](https://github.com/ggml-org/llama.cpp/releases/tag/v1.3.0) 的 `f1abd29bce8675f9c57a8d970e8a520b37f87b2a`，构建时核对提交和工作区。可设 `LLAMA_SOURCE` 指向自己的干净检出目录。

```sh
# 在仓库根目录运行
./scripts/build_local.sh
FUYAO_LOCAL=1 ./scripts/package_app.sh
# 不带本机推理组件，仍可使用本机指令或自选服务
FUYAO_LOCAL=0 ./scripts/package_app.sh
```

第二次打包会替换第一次生成的 `build/FuYao.app`。需要保留两个版本时，打第二个包前复制第一个。默认 `FUYAO_LOCAL=auto` 仅在已有编译产物时包含推理组件。构建脚本均不下载权重。

Metal 编译组件可通过 [Xcode 的附加组件](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components) 安装。设置 `FUYAO_METAL=1` 后执行 `build_local.sh` 会预编译 GPU 内核。设为 `0` 时，在第一次推理时由系统编译，包更小。默认取决于 `xcrun metal --version` 是否成功。生成的组件只依赖系统库。第三方声明随组件放在 `Contents/Resources/LocalRunner-LICENSES.txt`。

## 重现实验

```sh
./scripts/build_rust.sh release
export FUYAO_NATIVE_RUNNER="$PWD/build/local/FuYaoLocal"
export FUYAO_NATIVE_WEIGHTS="$HOME/Library/Application Support/FuYao/Models/Qwen3.5-4B-Q4_K_M.gguf"

python3 scripts/model_probe.py --runner "$FUYAO_NATIVE_RUNNER" \
  --weights "$FUYAO_NATIVE_WEIGHTS" --repeat 3

(cd apps/macos && swift test --filter 'LocalModelTests.test(Spreadsheet|Bilingual)')
(cd apps/macos && FUYAO_TEST_MODEL_DOWNLOAD=1 swift test --filter OnDevicePackTests)
```

第一项使用虚构界面、文件名和搜索摘要，衡量一次模型回复中的提议，无真实点击。第二项经 Swift、Rust 和实际模型进程处理问题与临时表格，保存前检查提议，保存后重读工作簿。第三项的可选 HTTPS 测试只取固定版次 432 字节的公开说明文件，校验长度和失败路径。桌面已解锁时可运行整个 `LocalModelTests`，额外验证指引是否只标记目标。

## 连接自己的模型

「设置 → 模型」提供 Ollama、LM Studio 和自定义地址。协议由服务决定，选择支持工具调用和流式返回的模型。以 [MLX LM](https://github.com/ml-explore/mlx-lm) 及 [4 位 Qwen3.5 4B](https://huggingface.co/mlx-community/Qwen3.5-4B-4bit) 为例，单独部署后在扶摇填写本机 Chat Completions 地址，使用服务公布的模型名。可用 `python3 scripts/model_probe.py --port 8080 --model 模型名` 验证本机服务。脚本只向 IPv4 回环地址的指定端口发送测试内容。

## Running on your own Mac

Use **Settings → Models → Qwen3.5 4B**. Choose **Download and use** or import the exact GGUF listed above. Leave 4 GB of disk space available. The app keeps its own verified copy. You can remove it in Models. Ask “What model am I using?”, say “Use the local model”, or switch back with “Use local commands only”.

The built-in runner understands text and accessible controls. It starts on demand and unloads after two idle minutes. Its private pipe carries no provider credentials and opens no network listener. Web search, downloads and external services have their own network requirements. A local server may itself forward data. Check its configuration before using it with sensitive files.

To build from source, install CMake and run `./scripts/build_local.sh`, then `FUYAO_LOCAL=1 ./scripts/package_app.sh`. The optional Metal Toolchain speeds up first use. A slim build with `FUYAO_LOCAL=0` retains deterministic commands and separately configured model services. See the reproducible commands above for synthetic tests. No cloud account is needed for these tests.
