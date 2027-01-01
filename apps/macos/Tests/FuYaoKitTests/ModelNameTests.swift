import XCTest
@testable import FuYaoKit

final class ModelNameTests: XCTestCase {
    func testIdentifiersReadLikeNames() {
        let cases = [
            "gpt-6.1-terra": "GPT 6.1 Terra", "GPT-6.1 Terra": "GPT 6.1 Terra", "gpt-6.3-astra": "GPT 6.3 Astra",
            "gpt-4o-mini": "GPT 4o Mini", "gpt-4.1": "GPT 4.1", "o4-mini": "o4 Mini", "gpt-oss-120b": "GPT OSS 120B", "chatgpt-4o-latest": "ChatGPT 4o",
            "claude-opus-5-6": "Claude Opus 5.6", "claude-3-5-sonnet-20241022": "Claude 3.5 Sonnet", "anthropic/claude-sonnet-5-6": "Claude Sonnet 5.6",
            "claude-sonnet-4-20250514": "Claude Sonnet 4", "claude-haiku-5-5@20261101": "Claude Haiku 5.5",
            "deepseek-flash": "DeepSeek Flash", "deepseek-chat": "DeepSeek Chat", "deepseek-r1-0528": "DeepSeek R1 0528", "deepseek-ai/DeepSeek-V3.2": "DeepSeek V3.2",
            "deepseek-r1:8b": "DeepSeek R1 8B",
            "qwen4-max": "Qwen 4 Max", "qwen3:4b": "Qwen 3 4B", "Qwen3.5 4B": "Qwen 3.5 4B", "Qwen/Qwen2.5-VL-72B-Instruct": "Qwen 2.5 VL 72B Instruct",
            "qwen3-235b-a22b": "Qwen 3 235B A22B", "Qwen3.5-4B-Q4_K_M": "Qwen 3.5 4B Q4_K_M", "qwen-plus-2025-09-11": "Qwen Plus",
            "llama3.1:latest": "Llama 3.1", "llama-3.3-70b-versatile": "Llama 3.3 70B Versatile", "mixtral-8x7b": "Mixtral 8x7B", "gemma-3n-e4b-it": "Gemma 3n E4B IT",
            "gemini-3.1-pro-preview": "Gemini 3.1 Pro Preview", "models/gemini-2.5-flash": "Gemini 2.5 Flash", "glm-5.1": "GLM 5.1", "glm-4-9b-chat": "GLM 4 9B Chat",
            "kimi-k2.5": "Kimi K2.5", "kimi-k2-0905-preview": "Kimi K2 0905 Preview", "moonshot-v1-128k": "Moonshot V1 128K",
            "MiniMax-M2": "MiniMax M2", "doubao-seed-1.6": "Doubao Seed 1.6", "x-ai/grok-4": "Grok 4", "mlx-community/phi-4-4bit": "Phi 4 4-bit", "豆包": "豆包", "": "",
        ]
        for (raw, want) in cases { XCTAssertEqual(ModelName.pretty(raw), want, raw) }
    }

    func testDatedVariantsStayApart() {
        let previous: AppLanguage = AppLanguage.usesEnglish ? .english : .chinese
        defer { AppLanguage.apply(previous) }
        let names = ["gpt-5", "gpt-5-2025-08-07", "o3"]
        AppLanguage.apply(.chinese)
        XCTAssertEqual(ModelName.list(names), ["GPT 5", "GPT 5（2025-08-07）", "o3"])
        AppLanguage.apply(.english)
        XCTAssertEqual(ModelName.list(names), ["GPT 5", "GPT 5 (2025-08-07)", "o3"])
        let odd = ModelName.list(["a/phi-4", "b/phi-4"])
        XCTAssertEqual(Set(odd).count, 2)
    }

    func testProfileShowsTheNameButSendsTheIdentifier() {
        let p = ModelProfile(id: "x", name: "X", dialect: .chat, baseUrl: "http://127.0.0.1/v1", model: "gpt-6.1-terra", vision: false)
        XCTAssertEqual(p.short, "GPT 6.1 Terra")
        XCTAssertEqual(p.wire["model"] as? String, "gpt-6.1-terra")
    }
}
