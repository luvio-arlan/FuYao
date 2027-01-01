// Copyright 2026 FuYao contributors. Apache-2.0.
// The parent owns the conversation, action policy and model file. This optional
// worker implements exactly one text-completion RPC over private pipes. No HTTP
// listener, model downloading, file tools, system commands or MCP servers.
#include "common.h"
#include "llama.h"
#include "log.h"
#include "server-context.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

namespace {
constexpr uint32_t max_frame = 2u * 1024 * 1024;
constexpr const char * model_name = "Qwen3.5-4B-Q4_K_M";

// kind (u8), length (u32 big endian), then that many bytes. No delimiter
// assumptions: UTF-8 or an SSE event may span several data frames.
void emit(char type, const std::string & data = {}) {
    if (data.size() > max_frame) throw std::length_error("frame");
    const auto n = static_cast<uint32_t>(data.size());
    const char header[] = {type, char(n >> 24), char(n >> 16), char(n >> 8), char(n)};
    std::cout.write(header, sizeof(header)).write(data.data(), n).flush();
    if (!std::cout) throw std::runtime_error("pipe");
}

bool next_request(std::string & body) {
    std::array<uint8_t, 5> h;
    if (!std::cin.read(reinterpret_cast<char *>(h.data()), h.size())) {
        if (std::cin.eof() && std::cin.gcount() == 0) return false;
        throw std::runtime_error("header");
    }
    const uint32_t n = uint32_t(h[1]) << 24 | uint32_t(h[2]) << 16 | uint32_t(h[3]) << 8 | h[4];
    if (h[0] != 'Q' || n == 0 || n > max_frame) throw std::length_error("request");
    body.resize(n);
    if (!std::cin.read(body.data(), n)) throw std::runtime_error("truncated");
    return true;
}

// Copy the two data fields we support. A request cannot override inference
// parameters, the template, model path or the service configuration.
std::string compose(const std::string & input) {
    auto src = common_json::parse(input);
    auto & messages = src.at("messages");
    if (src.at("model") != model_name || !messages.is_array() || messages.empty() || messages.size() > 192) {
        throw std::invalid_argument("model or messages");
    }
    for (const auto & message : messages) {
        const auto & role = message.at("role");
        if (role != "system" && role != "user" && role != "assistant" && role != "tool") {
            throw std::invalid_argument("role");
        }
        if (!message.at("content").is_string()) throw std::invalid_argument("text only");
    }
    common_json body = {
        {"model", model_name}, {"messages", std::move(messages)}, {"stream", true},
        {"stream_options", {{"include_usage", true}}}, {"temperature", 0.0},
        {"max_tokens", 1536}, {"cache_prompt", true}
    };
    if (src.contains("tools")) {
        const auto & tools = src.at("tools");
        if (!tools.is_array() || tools.size() > 32) throw std::invalid_argument("tools");
        for (const auto & tool : tools) {
            if (tool.at("type") != "function") throw std::invalid_argument("function");
        }
        if (!tools.empty()) body["tools"] = std::move(src.at("tools"));
    }
    return body.dump();
}

void answer(server_routes & routes, const std::string & input) {
    const std::function<bool()> stopped = [] { return !std::cout.good(); };
    // Use the upstream chat formatter directly. This is never registered as
    // an HTTP endpoint, and its only output is the existing SSE byte stream.
    server_http_req req{{}, {}, "/v1/chat/completions", {}, compose(input), {}, stopped};
    auto res = routes.post_chat_completions(req);
    if (!res || res->status != 200 || !res->is_stream()) {
        emit('F', "request");
        return;
    }
    emit('S', "200");
    bool more;
    do {
        std::string data;
        more = res->next(data);
        if (!data.empty()) emit('D', data);
    } while (more);
    res->on_complete();
    emit('E');
}

int run(const std::string & file) {
    common_params params;
    params.model.path = file;
    params.model_alias.insert(model_name);
    params.offline = true;
    params.use_jinja = true;
    params.enable_reasoning = 0;
    params.default_template_kwargs["enable_thinking"] = "false";
    params.sampling.temp = 0;
    params.sampling.seed = 42;
    params.n_ctx = 16384;
    params.n_parallel = 1;
    params.cache_ram_mib = 256;
    params.cache_ram_explicit = true;
    params.cache_disk_path.clear();
    params.cpuparams.n_threads = std::clamp(int(std::thread::hardware_concurrency()) / 2, 2, 6);
    params.cpuparams.poll = 0;
    params.cpuparams_batch = params.cpuparams;
    params.warmup = false;
    params.fit_params = false;

    server_context context;
    server_routes routes(params, context);
    if (!context.load_model(params)) return 3;
    routes.update_meta(context);
    std::thread decoder([&] { context.start_loop(); });
    int result = 0;
    try {
        emit('H', "FY01");
        std::string input;
        while (next_request(input)) {
            try {
                answer(routes, input);
            } catch (const std::exception &) {
                // Parser errors may contain a fragment of the original request.
                // Never forward diagnostics or prompts to the host or its logs.
                emit('F', "request");
            }
        }
    } catch (...) {
        result = 4;
    }
    context.terminate();
    decoder.join();
    return result;
}
} // namespace

int main(int argc, char ** argv) {
    if (argc != 2) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    std::ios::sync_with_stdio(false);
    try {
        const std::filesystem::path file(argv[1]);
        if (!file.is_absolute() || file.extension() != ".gguf" || !std::filesystem::is_regular_file(file)
            || std::filesystem::is_symlink(file)) return 2;
        common_init();
        common_log_set_verbosity_thold(-1);
        llama_backend_init();
        const int result = run(file.string());
        llama_backend_free();
        return result;
    } catch (...) {
        return 3;
    }
}
