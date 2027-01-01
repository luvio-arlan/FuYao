//! 三套模型协议，一份对话。
//!
//! 对话只追加、不改写：前缀一字不变，提供方的缓存才能一直命中，思考块也才能原样带回。
//! 同一个模型的回复原样重放；中途换了模型，就用中立的文字与调用重建。

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::sse::Sse;
use crate::steps::StepStream;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Dialect {
    /// Anthropic Messages。
    Messages,
    /// OpenAI Responses。GPT-6 系列只在这里能用工具。
    Responses,
    /// Chat Completions。多数国内厂商与本机推理服务都讲这一种。
    Chat,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Profile {
    pub id: String,
    pub dialect: Dialect,
    pub base_url: String,
    pub model: String,
    #[serde(default)]
    pub vision: bool,
    /// 想多深：`low` / `medium` / `high`。空则用模型自己的默认值。
    #[serde(default)]
    pub effort: Option<String>,
    /// 用的是用户 ChatGPT 套餐里的额度，不是按量付费的密钥。能用的参数和工具写法都不一样。
    #[serde(default)]
    pub plan: bool,
}

/// 套餐通道要求工具归在一个名下，不能直接摆在最外层。
const GROUP: &str = "fuyao";

impl Profile {
    pub(crate) fn bundled(&self) -> bool {
        self.id == "fuyao.qwen35.4b" && self.base_url == "fuyao://localhost/on-device"
    }

    pub fn host(&self) -> &str {
        let rest = self.base_url.split("://").nth(1).unwrap_or(&self.base_url);
        let authority = rest.split(['/', '?', '#']).next().unwrap_or(rest);
        authority.rsplit('@').next().unwrap_or(authority)
    }

    /// 只有真正的回环地址才算本机。局域网里的另一台机器也是外发。
    pub fn is_local(&self) -> bool {
        let h = self.host();
        let name = if h.starts_with('[') {
            h.split(']').next().map_or(h, |x| x.trim_start_matches('['))
        } else {
            h.split(':').next().unwrap_or(h)
        };
        matches!(name, "localhost" | "127.0.0.1" | "::1")
    }

    fn key(&self) -> String {
        let plan = if self.plan { "|plan" } else { "" };
        format!("{}|{}{plan}", self.host(), self.model)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Call {
    pub id: String,
    pub name: String,
    /// 参数原文。解析失败时如实退回给模型，不猜。
    pub args: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Outcome {
    pub id: String,
    pub text: String,
    #[serde(default)]
    pub error: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Turn {
    User {
        text: String,
        images: Vec<String>,
    },
    Assistant {
        text: String,
        calls: Vec<Call>,
        from: String,
        native: Vec<Value>,
    },
    Results {
        items: Vec<Outcome>,
        images: Vec<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Request {
    pub url: String,
    /// 值里的 `{key}` 由平台在发送的那一刻换成钥匙串里的密钥；内核从头到尾见不到密钥。
    pub headers: Vec<(String, String)>,
    pub body: String,
}

#[derive(Clone)]
pub struct Tool {
    pub name: &'static str,
    pub about: &'static str,
    pub schema: Value,
}

fn join(base: &str, path: &str) -> String {
    format!("{}/{path}", base.trim_end_matches('/'))
}

fn args_or_empty(raw: &str) -> Value {
    serde_json::from_str::<Map<String, Value>>(raw).map_or_else(|_| json!({}), Value::Object)
}

pub fn request(p: &Profile, system: &str, tools: &[Tool], turns: &[Turn]) -> Request {
    let (path, mut body, auth) = match p.dialect {
        Dialect::Messages => (
            "v1/messages",
            messages(p, system, tools, turns),
            "x-api-key",
        ),
        Dialect::Responses => (
            "responses",
            responses(p, system, tools, turns),
            "authorization",
        ),
        Dialect::Chat => (
            "chat/completions",
            chat(p, system, tools, turns),
            "authorization",
        ),
    };
    if tools.is_empty()
        && let Some(options) = body.as_object_mut()
    {
        options.remove("tools");
        options.remove("tool_choice");
        options.remove("parallel_tool_calls");
    }
    let bearer = if auth == "authorization" {
        "Bearer {key}"
    } else {
        "{key}"
    };
    let mut headers = vec![
        ("content-type".into(), "application/json".into()),
        ("accept".into(), "text/event-stream".into()),
        (auth.into(), bearer.into()),
    ];
    if p.dialect == Dialect::Messages {
        let official = p.host() == "api.anthropic.com";
        let version = if official { "2026-10-21" } else { "2023-06-01" };
        headers.push(("anthropic-version".into(), version.into()));
        if official && falls_back(&p.model) {
            headers.push((
                "anthropic-beta".into(),
                "server-side-fallback-2026-07-01".into(),
            ));
        }
    }
    Request {
        url: join(&p.base_url, path),
        headers,
        body: body.to_string(),
    }
}

/// 这些模型的安全分类器可能误拒，官方建议同时声明后备。
fn falls_back(model: &str) -> bool {
    [
        "claude-fable-5-",
        "claude-opus-5",
        "claude-sonnet-5-5",
        "claude-sonnet-5-6",
    ]
    .iter()
    .any(|m| model.starts_with(m))
}

fn messages(p: &Profile, system: &str, tools: &[Tool], turns: &[Turn]) -> Value {
    let official = p.host() == "api.anthropic.com";
    let image = |b64: &String| json!({"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": b64}});
    let list: Vec<Value> = turns
        .iter()
        .map(|t| match t {
            Turn::User { text, images } => {
                let mut c: Vec<Value> = images.iter().map(image).collect();
                c.push(json!({"type": "text", "text": text}));
                json!({"role": "user", "content": c})
            }
            Turn::Assistant { from, native, .. } if *from == p.key() => json!({"role": "assistant", "content": native}),
            Turn::Assistant { text, calls, .. } => {
                let mut c = Vec::new();
                if !text.trim().is_empty() {
                    c.push(json!({"type": "text", "text": text}));
                }
                c.extend(calls.iter().map(|k| json!({"type": "tool_use", "id": k.id, "name": k.name, "input": args_or_empty(&k.args)})));
                json!({"role": "assistant", "content": c})
            }
            Turn::Results { items, images } => {
                let mut c: Vec<Value> = items
                    .iter()
                    .map(|r| json!({"type": "tool_result", "tool_use_id": r.id, "content": r.text, "is_error": r.error}))
                    .collect();
                c.extend(images.iter().map(image));
                json!({"role": "user", "content": c})
            }
        })
        .collect();
    let mut body = json!({
        "model": p.model, "max_tokens": 32000, "stream": true, "messages": list,
        "system": [{"type": "text", "text": system}],
        "tools": tools.iter().map(|t| {
            let mut v = json!({"name": t.name, "description": t.about, "input_schema": t.schema});
            // 参数边写边发，不等服务端攒完再一次给。
            if official { v["eager_input_streaming"] = json!(true); }
            v
        }).collect::<Vec<_>>(),
    });
    if official {
        body["cache_control"] = json!({"type": "ephemeral"});
        if falls_back(&p.model) {
            body["fallbacks"] = json!("default");
        }
    }
    if let Some(e) = &p.effort
        && !p.model.contains("haiku-4")
    {
        body["output_config"] = json!({"effort": e});
    }
    body
}

fn responses(p: &Profile, system: &str, tools: &[Tool], turns: &[Turn]) -> Value {
    let image = |b64: &String| json!({"type": "input_image", "image_url": format!("data:image/jpeg;base64,{b64}")});
    let mut input: Vec<Value> = Vec::new();
    for t in turns {
        match t {
            Turn::User { text, images } => {
                let mut c = vec![json!({"type": "input_text", "text": text})];
                c.extend(images.iter().map(image));
                input.push(json!({"role": "user", "content": c}));
            }
            Turn::Assistant { from, native, .. } if *from == p.key() => {
                input.extend(native.iter().cloned())
            }
            Turn::Assistant { text, calls, .. } => {
                if !text.trim().is_empty() {
                    input.push(json!({"role": "assistant", "content": text}));
                }
                input.extend(calls.iter().map(|k| {
                    let mut v = json!({"type": "function_call", "call_id": k.id, "name": k.name, "arguments": args_or_empty(&k.args).to_string()});
                    if p.plan {
                        v["namespace"] = json!(GROUP);
                    }
                    v
                }));
            }
            Turn::Results { items, images } => {
                input.extend(items.iter().map(
                    |r| json!({"type": "function_call_output", "call_id": r.id, "output": r.text}),
                ));
                if !images.is_empty() {
                    input.push(json!({"role": "user", "content": images.iter().map(image).collect::<Vec<_>>()}));
                }
            }
        }
    }
    let list: Vec<Value> = tools.iter().map(|t| json!({"type": "function", "name": t.name, "description": t.about, "parameters": t.schema, "strict": false})).collect();
    let list = if p.plan {
        json!([{"type": "namespace", "name": GROUP, "description": "在用户的 Mac 上看界面、动手、读写用户交来的文件。", "tools": list}])
    } else {
        json!(list)
    };
    let mut body = json!({
        "model": p.model, "stream": true, "store": false, "instructions": system, "input": input,
        "include": ["reasoning.encrypted_content"],
        "tools": list,
    });
    if let Some(e) = &p.effort {
        body["reasoning"] = json!({"effort": e});
    }
    body
}

fn chat(p: &Profile, system: &str, tools: &[Tool], turns: &[Turn]) -> Value {
    let image = |b64: &String| json!({"type": "image_url", "image_url": {"url": format!("data:image/jpeg;base64,{b64}")}});
    let mut list = vec![json!({"role": "system", "content": system})];
    for t in turns {
        match t {
            Turn::User { text, images } if images.is_empty() => {
                list.push(json!({"role": "user", "content": text}))
            }
            Turn::User { text, images } => {
                let mut c = vec![json!({"type": "text", "text": text})];
                c.extend(images.iter().map(image));
                list.push(json!({"role": "user", "content": c}));
            }
            Turn::Assistant { from, native, .. } if *from == p.key() => {
                list.extend(native.iter().cloned())
            }
            Turn::Assistant { text, calls, .. } => {
                let calls: Vec<Call> = calls
                    .iter()
                    .map(|k| Call {
                        args: args_or_empty(&k.args).to_string(),
                        ..k.clone()
                    })
                    .collect();
                list.push(chat_reply(text, "", &calls));
            }
            Turn::Results { items, images } => {
                list.extend(
                    items
                        .iter()
                        .map(|r| json!({"role": "tool", "tool_call_id": r.id, "content": r.text})),
                );
                if !images.is_empty() {
                    list.push(json!({"role": "user", "content": images.iter().map(image).collect::<Vec<_>>()}));
                }
            }
        }
    }
    let mut body = json!({
        "model": p.model, "stream": true, "stream_options": {"include_usage": true}, "messages": list,
        "tools": tools.iter().map(|t| json!({"type": "function", "function": {"name": t.name, "description": t.about, "parameters": t.schema}})).collect::<Vec<_>>(),
    });
    if let Some(e) = &p.effort {
        body["reasoning_effort"] = json!(e);
    }
    body
}

fn chat_reply(text: &str, reasoning: &str, calls: &[Call]) -> Value {
    let mut v = json!({"role": "assistant", "content": text});
    // 带工具的多轮里，DeepSeek 一类的模型要求把思考原样带回，少了会报 400。
    if !reasoning.is_empty() {
        v["reasoning_content"] = json!(reasoning);
    }
    if !calls.is_empty() {
        v["tool_calls"] = calls
            .iter()
            .map(|k| json!({"id": k.id, "type": "function", "function": {"name": k.name, "arguments": k.args}}))
            .collect();
    }
    v
}

// ───────────────────────────── 收流 ─────────────────────────────

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    /// 模型在想，还没有可以给人看的内容。
    Thinking,
    Text(String),
    /// 第 `index` 步写完整了；整段调用可能还没写完。
    Step {
        call: String,
        index: usize,
        step: Value,
    },
    Usage {
        input: u64,
        cached: u64,
        output: u64,
    },
    End(Stop),
}

#[derive(Debug, Clone, PartialEq)]
pub enum Stop {
    /// 说完了，没有要做的。
    Done,
    /// 正常收尾，并要求执行工具。只有这一种情况可以动手。
    Tools,
    /// 被截断、被拒绝或没有正常结束。这一轮里的调用一个都不执行。
    Broken(String),
}

#[derive(Debug, Clone, Default)]
struct Open {
    call: Call0,
    steps: StepStream,
    count: usize,
}

#[derive(Debug, Clone, Default)]
struct Call0 {
    id: String,
    name: String,
}

/// 一次回复的解码器。收完后得到可以写进对话的一轮。
#[derive(Debug, Clone)]
pub struct Decoder {
    dialect: Dialect,
    from: String,
    sse: Sse,
    text: String,
    reasoning: String,
    open: Vec<(u64, Open)>,
    native: Vec<(u64, Value)>,
    stop: Option<Stop>,
    usage: (u64, u64, u64),
}

fn text_at<'a>(v: &'a Value, path: &str) -> &'a str {
    v.pointer(path).and_then(Value::as_str).unwrap_or_default()
}

fn num_at(v: &Value, path: &str) -> Option<u64> {
    v.pointer(path).and_then(Value::as_u64)
}

fn append(v: &mut Value, key: &str, s: &str) {
    if let Some(Value::String(old)) = v.get_mut(key) {
        old.push_str(s);
    } else {
        v[key] = json!(s);
    }
}

impl Decoder {
    pub fn new(p: &Profile) -> Self {
        Self {
            dialect: p.dialect,
            from: p.key(),
            sse: Sse::default(),
            text: String::new(),
            reasoning: String::new(),
            open: Vec::new(),
            native: Vec::new(),
            stop: None,
            usage: (0, 0, 0),
        }
    }

    pub fn push(&mut self, bytes: &[u8]) -> Vec<Event> {
        let list = self.sse.push(bytes);
        self.read(list)
    }

    /// 连接断开。没有等到正常收尾就断了，这一轮作废。
    pub fn end(&mut self) -> Vec<Event> {
        let list = self.sse.end();
        let mut out = self.read(list);
        // Chat 协议的收尾原因先到、用量后到，所以等连接结束才算数。
        let stop = match self.stop.take() {
            Some(Stop::Done) if !self.open.is_empty() && self.dialect != Dialect::Messages => {
                Stop::Tools
            }
            Some(s) => s,
            None => Stop::Broken("连接中断，回答没有收完".into()),
        };
        let (input, cached, output) = self.usage;
        if input + output > 0 {
            out.push(Event::Usage {
                input,
                cached,
                output,
            });
        }
        out.push(Event::End(stop));
        out
    }

    pub fn into_turn(self) -> Turn {
        let calls: Vec<Call> = self
            .open
            .into_iter()
            .map(|(_, o)| Call {
                id: o.call.id,
                name: o.call.name,
                args: o.steps.raw().to_owned(),
            })
            .collect();
        let native = match self.dialect {
            Dialect::Chat => {
                let clean: Vec<Call> = calls
                    .iter()
                    .map(|k| Call {
                        args: args_or_empty(&k.args).to_string(),
                        ..k.clone()
                    })
                    .collect();
                vec![chat_reply(&self.text, &self.reasoning, &clean)]
            }
            _ => self.native.into_iter().map(|(_, v)| v).collect(),
        };
        Turn::Assistant {
            text: self.text,
            calls,
            from: self.from,
            native,
        }
    }

    fn read(&mut self, list: Vec<String>) -> Vec<Event> {
        let mut out = Vec::new();
        for raw in list {
            let Ok(v) = serde_json::from_str::<Value>(&raw) else {
                continue;
            };
            match self.dialect {
                Dialect::Messages => self.on_messages(&v, &mut out),
                Dialect::Responses => self.on_responses(&v, &mut out),
                Dialect::Chat => self.on_chat(&v, &mut out),
            }
        }
        out
    }

    fn say(&mut self, s: &str, out: &mut Vec<Event>) {
        if !s.is_empty() {
            self.text.push_str(s);
            out.push(Event::Text(s.to_owned()));
        }
    }

    fn begin(&mut self, at: u64, id: &str, name: &str) {
        let id = if id.is_empty() {
            format!("call_{at}_{}", self.open.len())
        } else {
            id.to_owned()
        };
        self.open.push((
            at,
            Open {
                call: Call0 {
                    id,
                    name: name.to_owned(),
                },
                ..Open::default()
            },
        ));
    }

    fn args(&mut self, at: u64, delta: &str, out: &mut Vec<Event>) {
        let Some((_, o)) = self.open.iter_mut().rev().find(|(i, _)| *i == at) else {
            return;
        };
        for step in o.steps.push(delta) {
            out.push(Event::Step {
                call: o.call.id.clone(),
                index: o.count,
                step,
            });
            o.count += 1;
        }
    }

    fn slot(&mut self, at: u64) -> Option<&mut Value> {
        self.native
            .iter_mut()
            .find(|(i, _)| *i == at)
            .map(|(_, v)| v)
    }

    fn on_messages(&mut self, v: &Value, out: &mut Vec<Event>) {
        let at = num_at(v, "/index").unwrap_or(0);
        match text_at(v, "/type") {
            "message_start" => {
                let cached = num_at(v, "/message/usage/cache_read_input_tokens").unwrap_or(0);
                let wrote = num_at(v, "/message/usage/cache_creation_input_tokens").unwrap_or(0);
                self.usage.0 =
                    num_at(v, "/message/usage/input_tokens").unwrap_or(0) + cached + wrote;
                self.usage.1 = cached;
            }
            "content_block_start" => {
                let block = v.get("content_block").cloned().unwrap_or(Value::Null);
                match text_at(&block, "/type") {
                    "tool_use" => self.begin(at, text_at(&block, "/id"), text_at(&block, "/name")),
                    "text" => self.say(text_at(&block, "/text"), out),
                    _ => out.push(Event::Thinking),
                }
                self.native.push((at, block));
            }
            "content_block_delta" => {
                let d = v.get("delta").cloned().unwrap_or(Value::Null);
                match text_at(&d, "/type") {
                    "text_delta" => {
                        let s = text_at(&d, "/text").to_owned();
                        if let Some(b) = self.slot(at) {
                            append(b, "text", &s);
                        }
                        self.say(&s, out);
                    }
                    "input_json_delta" => self.args(at, text_at(&d, "/partial_json"), out),
                    "thinking_delta" => {
                        if let Some(b) = self.slot(at) {
                            append(b, "thinking", text_at(&d, "/thinking"));
                        }
                    }
                    "signature_delta" => {
                        if let Some(b) = self.slot(at) {
                            append(b, "signature", text_at(&d, "/signature"));
                        }
                    }
                    _ => {}
                }
            }
            "content_block_stop" => {
                let raw = self
                    .open
                    .iter()
                    .find(|(i, _)| *i == at)
                    .map(|(_, o)| o.steps.raw().to_owned());
                if let (Some(raw), Some(b)) = (raw, self.slot(at)) {
                    b["input"] = args_or_empty(&raw);
                }
            }
            "message_delta" => {
                self.usage.2 = num_at(v, "/usage/output_tokens").unwrap_or(self.usage.2);
                self.stop = Some(match text_at(v, "/delta/stop_reason") {
                    "tool_use" => Stop::Tools,
                    "end_turn" | "stop_sequence" => Stop::Done,
                    "refusal" => Stop::Broken("模型拒绝了这个请求".into()),
                    "max_tokens" | "model_context_window_exceeded" => {
                        Stop::Broken("回答太长，被截断了".into())
                    }
                    other => Stop::Broken(format!("模型没有正常结束：{other}")),
                });
            }
            "error" => self.stop = Some(Stop::Broken(blame(v))),
            _ => {}
        }
    }

    fn on_responses(&mut self, v: &Value, out: &mut Vec<Event>) {
        let at = num_at(v, "/output_index").unwrap_or(0);
        match text_at(v, "/type") {
            "response.output_item.added" => match text_at(v, "/item/type") {
                "function_call" => {
                    self.begin(at, text_at(v, "/item/call_id"), text_at(v, "/item/name"))
                }
                "reasoning" => out.push(Event::Thinking),
                _ => {}
            },
            "response.output_text.delta" | "response.refusal.delta" => {
                self.say(text_at(v, "/delta"), out)
            }
            "response.function_call_arguments.delta" => self.args(at, text_at(v, "/delta"), out),
            "response.output_item.done" => {
                // 有的兼容服务只给最终结果，不给中间增量。
                let whole = text_at(v, "/item/arguments").to_owned();
                if self
                    .open
                    .iter()
                    .any(|(i, o)| *i == at && o.steps.raw().is_empty())
                {
                    self.args(at, &whole, out);
                }
                if let Some(item) = v.get("item") {
                    self.native.push((at, item.clone()));
                }
            }
            t @ ("response.completed" | "response.incomplete" | "response.failed") => {
                self.usage = (
                    num_at(v, "/response/usage/input_tokens").unwrap_or(0),
                    num_at(v, "/response/usage/input_tokens_details/cached_tokens").unwrap_or(0),
                    num_at(v, "/response/usage/output_tokens").unwrap_or(0),
                );
                self.stop = Some(match t {
                    "response.completed" => Stop::Done,
                    "response.failed" => Stop::Broken(blame(v.get("response").unwrap_or(v))),
                    _ => Stop::Broken("回答没有写完".into()),
                });
            }
            "error" => self.stop = Some(Stop::Broken(blame(v))),
            _ => {}
        }
    }

    fn on_chat(&mut self, v: &Value, out: &mut Vec<Event>) {
        if v.get("error").is_some_and(|e| !e.is_null()) {
            self.stop = Some(Stop::Broken(blame(v)));
            return;
        }
        if let Some(input) = num_at(v, "/usage/prompt_tokens") {
            let cached = num_at(v, "/usage/prompt_tokens_details/cached_tokens")
                .or_else(|| num_at(v, "/usage/prompt_cache_hit_tokens"));
            self.usage = (
                input,
                cached.unwrap_or(0),
                num_at(v, "/usage/completion_tokens").unwrap_or(0),
            );
        }
        let Some(c) = v.pointer("/choices/0") else {
            return;
        };
        let think = text_at(c, "/delta/reasoning_content");
        if !think.is_empty() || !text_at(c, "/delta/reasoning").is_empty() {
            self.reasoning.push_str(think);
            out.push(Event::Thinking);
        }
        self.say(text_at(c, "/delta/content"), out);
        for (n, k) in c
            .pointer("/delta/tool_calls")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .enumerate()
        {
            // 有的服务端不给序号，或者每个调用都写成 0，只靠 id 区分。
            let at = num_at(k, "/index").unwrap_or(n as u64);
            let id = text_at(k, "/id");
            let known = self.open.iter().rev().find(|(i, _)| *i == at);
            if known.is_none_or(|(_, o)| !id.is_empty() && o.call.id != id) {
                self.begin(at, id, text_at(k, "/function/name"));
            }
            match k.pointer("/function/arguments") {
                Some(Value::String(s)) => self.args(at, s, out),
                Some(o @ Value::Object(_)) => self.args(at, &o.to_string(), out),
                _ => {}
            }
        }
        match text_at(c, "/finish_reason") {
            "" => {}
            "stop" | "tool_calls" | "function_call" => self.stop = Some(Stop::Done),
            "length" => self.stop = Some(Stop::Broken("回答太长，被截断了".into())),
            "content_filter" => self.stop = Some(Stop::Broken("内容被模型服务拦下了".into())),
            other => self.stop = Some(Stop::Broken(format!("模型没有正常结束：{other}"))),
        }
    }
}

fn blame(v: &Value) -> String {
    let m = ["/error/message", "/message", "/error"]
        .iter()
        .map(|p| text_at(v, p))
        .find(|s| !s.is_empty());
    m.unwrap_or("模型服务出错了").chars().take(200).collect()
}

/// 把 HTTP 失败说成人话。第二个值表示值得原样再试一次。
pub fn explain(status: u16, body: &str) -> (String, bool) {
    let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let v = v.get(0).cloned().unwrap_or(v);
    let said = if v.is_object() {
        blame(&v)
    } else {
        String::new()
    };
    let tail = if said.is_empty() || said == "模型服务出错了" {
        String::new()
    } else {
        format!("对方说：{said}")
    };
    // 用 ChatGPT 额度时的几种情况，换密钥或重试都没有用，要说清楚该怎么办。
    let code = text_at(&v, "/error/code");
    for (k, say, again) in [
        (
            "usage_limit_exceeded",
            "ChatGPT 套餐这一段的额度用完了。等它恢复，或者先换一个模型。",
            false,
        ),
        (
            "user_not_eligible",
            "这个 ChatGPT 账号的套餐或地区，暂时不能把额度给别的应用用。可以改用密钥。",
            false,
        ),
        (
            "invalid_user",
            "ChatGPT 登录过期了，到设置里重新登录一次。",
            false,
        ),
        (
            "unsupported_capability",
            "这个模型不支持扶摇需要的功能，换一个模型试试。",
            false,
        ),
        ("usage_unavailable", "暂时查不到 ChatGPT 额度。", true),
        ("user_unavailable", "ChatGPT 暂时连不上。", true),
    ] {
        if code.starts_with("subscription_sharing_") && code.ends_with(k) {
            return (say.into(), again);
        }
    }
    let (head, again) = match status {
        401 | 403 => ("密钥不对，或者没有这个模型的权限。", false),
        402 => ("账户余额不足。", false),
        404 => ("找不到这个模型或地址。", false),
        413 => ("内容太多，超过了模型一次能看的量。", false),
        429 => ("请求太频繁，或者额度用完了。", true),
        500..=599 => ("模型服务暂时不可用。", true),
        _ => ("模型没有接受这个请求。", false),
    };
    (format!("{head}{tail}"), again)
}
