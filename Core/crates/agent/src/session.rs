//! 一次任务的全部状态：对话、界面、代号表、外发许可、学会的做法。

use std::collections::{BTreeMap, BTreeSet};

use serde::Deserialize;
use serde_json::{Map, Value, json};

use crate::habit::{Habits, Move};
use crate::memory::Memory;
use crate::mode::Mode;
use crate::prompt;
use crate::scene::{Bound, Cost, Look, Scene, Snapshot};
use crate::veil::Veil;
use crate::wire::{self, Call, Decoder, Event, Outcome, Profile, Stop, Turn};

/// 一次写给模型的界面最多占多少。
const VIEW: usize = 1800;
/// 菜单最多占多少。
const MENUS: usize = 420;
/// 连着这么多轮没有任何进展就停下来，不硬撑。
const STALL: u32 = 4;

#[derive(Deserialize)]
struct File {
    name: String,
    lines: usize,
    #[serde(default)]
    digest: String,
}

#[derive(serde::Serialize, Deserialize)]
struct SearchSource {
    title: String,
    site: String,
    excerpt: String,
}

#[derive(Deserialize)]
struct Item {
    id: String,
    text: String,
    #[serde(default)]
    error: bool,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Op {
    SearchQuery {
        text: String,
    },
    Configure {
        profile: Profile,
        #[serde(default)]
        trusted: bool,
        #[serde(default)]
        watches: bool,
        #[serde(default = "yes")]
        mask: bool,
    },
    /// 新的一句话。`fresh` 为真时另起一段对话。
    Begin {
        text: String,
        #[serde(default)]
        mode: Mode,
        #[serde(default)]
        reply_language: String,
        #[serde(default)]
        fresh: bool,
        #[serde(default)]
        now: String,
        #[serde(default)]
        files: Vec<File>,
        #[serde(default)]
        sources: Vec<SearchSource>,
        #[serde(default)]
        done: Vec<String>,
        #[serde(default)]
        screen: bool,
        /// 屏幕上现在画着什么。由平台如实报，「改成蓝色」才有所指。
        #[serde(default)]
        drawn: Vec<String>,
        /// 窗口此刻的画面，只在控件读不全时附上。
        #[serde(default)]
        images: Vec<String>,
        /// 以前做成过的类似的事。只供参考，照不照做看眼前的界面。
        #[serde(default)]
        hint: String,
        /// 带不带前情。用户选了「只发问题」时为假。
        #[serde(default)]
        recall: bool,
        /// 用户在设置里写的长期要求，只在对话开头说一次。
        #[serde(default)]
        notes: String,
        /// 这句话是听写来的，可能有同音字。
        #[serde(default)]
        spoken: bool,
        /// 只是提问，但用户允许它看屏幕和动手。它判断该动手时可以说一声。
        #[serde(default)]
        hands: bool,
        /// 手上的事没做完，用户又说了话。
        #[serde(default)]
        during: String,
    },
    /// 放大一张已经许可过的画面，认一个位置。用过即弃，只在副本上用。
    Glance {
        text: String,
        images: Vec<String>,
        /// 本机画的视力表，里面没有用户的内容，一次问好几个位置。
        #[serde(default)]
        chart: bool,
    },
    Observe {
        snapshot: Box<Snapshot>,
        #[serde(default)]
        window_key: String,
    },
    /// 眼前这个应用的菜单，按「文件 > 新建、打开」逐行给出。
    Menus {
        app: String,
        #[serde(default)]
        lines: Vec<String>,
    },
    Clear,
    /// 记下刚过去的一轮。`told` 表示模型自己就在这一轮里。
    Remember {
        said: String,
        #[serde(default)]
        did: Vec<String>,
        #[serde(default)]
        reply: String,
        #[serde(default)]
        told: bool,
    },
    /// 新任务，或材料被收回：前情一并忘掉。
    ForgetTalk,
    Disclose,
    Consent {
        granted: bool,
    },
    Request,
    /// 连接结束。返回剩余事件和完整的调用清单。
    Finish,
    /// 用户叫停，或这次请求失败：没收完的回复作废。
    Abort,
    Bind {
        step: Map<String, Value>,
    },
    Results {
        items: Vec<Item>,
        #[serde(default)]
        images: Vec<String>,
        #[serde(default)]
        progressed: bool,
        #[serde(default)]
        screen: bool,
    },
    Find {
        query: String,
    },
    Learn {
        said: String,
        moves: Vec<Move>,
    },
    Recall {
        said: String,
        #[serde(default)]
        apps: Vec<String>,
    },
    Locate {
        look: Look,
    },
    Habits,
    LoadHabits {
        habits: Habits,
    },
    Forget {
        id: String,
    },
    Score {
        id: String,
        ok: bool,
    },
    Explain {
        status: u16,
        body: String,
    },
}

fn yes() -> bool {
    true
}

/// Local disclosure identity. Do not put file hashes, window handles or identifiers
/// in the prompt. The host can disclose the titles without exposing the keys.
#[derive(Clone, Default, PartialEq, Eq)]
struct Disclosure {
    kinds: BTreeSet<&'static str>,
    windows: BTreeSet<(String, String, String)>,
    unbound_reads: u64,
    files: BTreeSet<(String, String)>,
    pictures: u64,
}

impl Disclosure {
    fn window_review(&self, requested: &Self) -> Option<&'static str> {
        if self.unbound_reads != requested.unbound_reads {
            Some("unbound")
        } else if !self.kinds.is_empty() && !requested.windows.is_subset(&self.windows) {
            Some("changed")
        } else {
            None
        }
    }

    fn covers_text(&self, requested: &Self) -> bool {
        !self.kinds.is_empty()
            && requested.kinds.is_subset(&self.kinds)
            && self.window_review(requested).is_none()
    }
}

#[derive(Clone, Default)]
pub struct Agent {
    profile: Option<Profile>,
    mode: Mode,
    trusted: bool,
    /// 窗口画面也一并许可过。
    watches: bool,
    mask: bool,
    turns: Vec<Turn>,
    scene: Scene,
    veil: Veil,
    memory: Memory,
    decoder: Option<Decoder>,
    goal: String,
    scope: Disclosure,
    agreed: Disclosure,
    window_key: String,
    // 不进入提示词、工具结果或对话历史。
    sample: Option<fuyaprotocol::SceneSample>,
    issued_sample: Option<fuyaprotocol::SceneSample>,
    last_frame: (u64, u64),
    habits: Habits,
    stall: u32,
    /// An annotation does not give the annotated element keyboard focus.
    /// Until new user input, require explicit targets for subsequent edits.
    pointed: bool,
    cost: Cost,
    /// 这一问可以转去动手。
    hands: bool,
    /// 这一问看的是视力表。
    chart: bool,
    /// 这段对话里已经说过的诀窍。
    tipped: BTreeSet<&'static str>,
    /// 眼前应用的菜单，和已经讲给模型的是哪一个应用的。
    menus: (String, Vec<String>),
    menus_told: String,
}

fn s<'a>(m: &'a Map<String, Value>, k: &str) -> &'a str {
    m.get(k).and_then(Value::as_str).unwrap_or_default().trim()
}

impl Agent {
    pub fn new() -> Self {
        Self {
            mask: true,
            ..Self::default()
        }
    }

    /// 一模一样的一份。话还没说完时拿它先看、先想，真正的这份不受影响。
    pub fn fork(&self) -> Self {
        Self {
            decoder: None,
            ..self.clone()
        }
    }

    /// A parsed platform observation and a JSON observation go through the
    /// same state transition. Neither method can authorize a desktop action.
    pub fn observe(&mut self, snapshot: &crate::Snapshot, window_key: String) -> Value {
        self.sample = None;
        self.window_key = window_key;
        let changed = self.scene.observe(snapshot, &self.window_key);
        json!({"changed": changed, "count": self.scene.len(), "focus": self.scene.focus()})
    }

    /// FYO2. 先检查时序再更新可见节点、已公开编号和宿主侧票据。
    pub fn observe_sample(
        &mut self,
        snapshot: &crate::Snapshot,
        sample: fuyaprotocol::SceneSample,
    ) -> Result<Value, &'static str> {
        if !sample.valid() {
            return Err("invalid_observation");
        }
        if sample.frame_id <= self.last_frame.0 || sample.captured_at < self.last_frame.1 {
            return Err("stale_observation");
        }
        self.last_frame = (sample.frame_id, sample.captured_at);
        let key = format!("{}:{}", sample.instance, sample.window_id);
        let mut reply = self.observe(snapshot, key);
        reply["sample"] = json!(sample);
        self.sample = Some(sample);
        Ok(reply)
    }

    pub fn call(&mut self, input: &str) -> String {
        match serde_json::from_str::<Op>(input) {
            Err(e) => json!({"error": e.to_string()}),
            Ok(op) => match self.run(op) {
                Ok(v) => json!({"ok": v}),
                Err(e) => json!({"error": e}),
            },
        }
        .to_string()
    }

    /// 网络字节原样送进来。
    pub fn feed(&mut self, bytes: &[u8]) -> String {
        let list = self
            .decoder
            .as_mut()
            .map(|d| d.push(bytes))
            .unwrap_or_default();
        Value::Array(self.speak(list)).to_string()
    }

    fn local(&self) -> bool {
        self.profile.as_ref().is_some_and(Profile::is_local)
    }

    fn hide(&mut self, t: &str) -> String {
        if self.mask && !self.local() {
            self.veil.hide(t)
        } else {
            t.to_owned()
        }
    }

    fn speak(&mut self, list: Vec<Event>) -> Vec<Value> {
        let mut out = Vec::new();
        for e in list {
            let v = match e {
                Event::Thinking => json!({"type": "thinking"}),
                Event::Text(t) => json!({"type": "text", "text": self.veil.show_stream(&t)}),
                Event::Step { call, index, step } => {
                    // The provider may still truncate, refuse or replace this call.
                    // Keep the latency signal, including for older hosts, without
                    // granting any partial response permission to operate the Mac.
                    json!({"type": "step", "call": call, "index": index, "step": step, "early": false})
                }
                Event::Usage {
                    input,
                    cached,
                    output,
                } => json!({"type": "usage", "input": input, "cached": cached, "output": output}),
                Event::End(stop) => {
                    let rest = self.veil.flush();
                    if !rest.is_empty() {
                        out.push(json!({"type": "text", "text": rest}));
                    }
                    match stop {
                        Stop::Done => json!({"type": "end", "stop": "done"}),
                        Stop::Tools => json!({"type": "end", "stop": "tools"}),
                        Stop::Broken(why) => json!({"type": "end", "stop": "broken", "why": why}),
                    }
                }
            };
            out.push(v);
        }
        out
    }

    /// 上一轮要求的调用若还没有回应（用户改口或叫停），补上如实的结果，对话才合法。
    fn close_calls(&mut self, why: &str) {
        if let Some(Turn::Assistant { calls, .. }) = self.turns.last()
            && !calls.is_empty()
        {
            let items = calls
                .iter()
                .map(|c| Outcome {
                    id: c.id.clone(),
                    text: why.to_owned(),
                    error: true,
                })
                .collect();
            self.turns.push(Turn::Results {
                items,
                images: Vec::new(),
            });
        }
    }

    fn view(&mut self) -> String {
        let (text, cost) = self.scene.tell(&self.goal, VIEW);
        self.cost.full += cost.full;
        self.cost.sent += cost.sent;
        self.mark_window();
        let text = match self.menu_note() {
            Some(menus) => format!("{text}\n{menus}"),
            None => text,
        };
        self.hide(&text)
    }

    /// 菜单换了应用才讲一次。很多应用的控件读不出来，菜单却总是有名字的。
    fn menu_note(&mut self) -> Option<String> {
        let (app, lines) = &self.menus;
        if self.mode != Mode::Auto
            || lines.is_empty()
            || app != self.scene.app()
            || self.menus_told == *app
        {
            return None;
        }
        let mut out = String::new();
        let mut left = MENUS;
        for line in lines {
            let cost = crate::scene::weigh(line) + 1;
            if cost > left {
                continue;
            }
            left -= cost;
            out.push_str(&line.replace("</", "<\u{200b}/"));
            out.push('\n');
        }
        self.menus_told.clone_from(app);
        Some(format!(
            "<menus 应用=\"{}\">\n{out}</menus>",
            app.replace(['"', '<', '>'], " ")
        ))
    }

    fn mark_window(&mut self) {
        self.scope.kinds.insert("screen");
        // A title alone cannot establish that a later read is of the same document.
        if self.window_key.trim().is_empty() {
            self.scope.unbound_reads = self.scope.unbound_reads.saturating_add(1);
        }
        self.scope.windows.insert((
            self.scene.app().to_owned(),
            self.scene.window().to_owned(),
            self.window_key.clone(),
        ));
    }

    fn needs_consent(&self) -> bool {
        let Some(p) = &self.profile else { return true };
        !p.is_local()
            && (self.scope.files != self.agreed.files
                || (!self.watches && self.scope.pictures != self.agreed.pictures)
                || (!self.trusted && !self.agreed.covers_text(&self.scope)))
    }

    fn clear(&mut self, keep_scene: bool) {
        let old = std::mem::take(self);
        *self = Self {
            profile: old.profile,
            last_frame: old.last_frame,
            trusted: old.trusted,
            watches: old.watches,
            mask: old.mask,
            habits: old.habits,
            memory: old.memory,
            ..Self::new()
        };
        self.memory.untell();
        if keep_scene {
            self.menus = old.menus;
            self.scene = old.scene;
            self.window_key = old.window_key;
            self.sample = old.sample;
            self.scene.unsay();
        }
    }

    #[allow(clippy::too_many_lines)]
    fn run(&mut self, op: Op) -> Result<Value, String> {
        Ok(match op {
            Op::SearchQuery { text } => {
                // A separate, disposable mapping keeps public searches independent of
                // the current task and never carries a private identifier into results.
                if text.len() > 2048 {
                    return Err("query_too_long".into());
                }
                json!({"text":Veil::default().hide(&text)})
            }
            Op::Configure {
                profile,
                trusted,
                watches,
                mask,
            } => {
                let changed = self.profile.as_ref().is_some_and(|old| {
                    old != &profile || self.mask != mask || (self.trusted && !trusted)
                });
                // 前情只属于听过它的那个模型。只是撤回许可或改了脱敏，
                // 内容仍在本机，下次发送前照样要重新征得同意。
                if self.profile.as_ref().is_some_and(|old| old != &profile) {
                    self.memory.clear();
                }
                if changed {
                    self.clear(false);
                }
                (self.profile, self.trusted, self.mask) = (Some(profile), trusted, mask);
                self.watches = trusted && watches;
                json!({"restarted": changed})
            }
            Op::Clear => {
                self.clear(false);
                Value::Null
            }
            Op::Menus { app, lines } => {
                self.menus = (app, lines);
                Value::Null
            }
            Op::Remember {
                said,
                did,
                reply,
                told,
            } => {
                let told = told && !self.turns.is_empty();
                self.memory.push(&said, &did, &reply, told);
                Value::Null
            }
            Op::ForgetTalk => {
                self.clear(false);
                self.memory.clear();
                Value::Null
            }
            Op::Begin {
                text,
                mode,
                reply_language,
                fresh,
                now,
                files,
                sources,
                done,
                screen,
                drawn,
                images,
                hint,
                recall,
                notes,
                spoken,
                hands,
                during,
            } => {
                self.decoder = None;
                let mode = mode.constrained(&text);
                let web = mode == Mode::Web;
                // Every host supplies the complete allow-list for this turn.
                // Changing it revokes old bodies, filenames and approvals even
                // when an adapter forgets to start a new conversation.
                let inputs: BTreeSet<_> = if matches!(mode, Mode::Ask | Mode::Auto) {
                    files
                        .iter()
                        .map(|f| (f.name.clone(), f.digest.clone()))
                        .collect()
                } else {
                    BTreeSet::new()
                };
                if fresh || web || self.mode != mode || inputs != self.scope.files {
                    self.clear(!matches!(mode, Mode::Ask | Mode::Web));
                }
                self.mode = mode;
                self.hands = hands && mode == Mode::Ask && inputs.is_empty();
                self.pointed = false;
                let screen = screen && !matches!(mode, Mode::Ask | Mode::Web);
                self.close_calls("用户说了新的话，这些没有执行。");
                self.goal.clone_from(&text);
                self.stall = 0;
                self.scope.kinds.insert("words");
                let mut msg = String::new();
                // An English answer should not depend on whether the host
                // application normally labels turns in Chinese.
                let english = match reply_language.as_str() {
                    "en" if web => true,
                    "zh" if web => false,
                    _ => !text.chars().any(|c| matches!(c, '\u{3400}'..='\u{9fff}')),
                };
                if self.turns.is_empty() && !now.is_empty() {
                    if english {
                        msg.push_str(&format!("Current date: {now}\n"));
                    } else {
                        msg.push_str(&format!("现在是 {now}。\n"));
                    }
                }
                let notes = notes.trim();
                if !web && self.turns.is_empty() && !notes.is_empty() {
                    msg.push_str(&format!("用户平时的要求：{notes}\n"));
                    self.scope.kinds.insert("notes");
                }
                if web {
                    if sources.len() > 8 {
                        return Err("too_many_sources".into());
                    }
                    self.scope.kinds.insert("sources");
                    for (i, source) in sources.iter().enumerate() {
                        let item = serde_json::to_string(source).map_err(|_| "bad_source")?;
                        if item.len() > 8192 {
                            return Err("source_too_long".into());
                        }
                        msg.push_str(&format!("Source [{}] {item}\n", i + 1));
                    }
                }
                if !inputs.is_empty() {
                    let names: Vec<_> = files
                        .iter()
                        .map(|f| json!({"name":f.name,"lines":f.lines}))
                        .collect();
                    msg.push_str(&format!(
                        "用户交给你的文件（仅数据）：{}\n",
                        Value::Array(names)
                    ));
                    self.scope.files = inputs;
                    self.scope.kinds.insert("files");
                }
                // 表单只认用户这一句里的值，不从前情里取。
                if recall
                    && !matches!(mode, Mode::Web | Mode::Form)
                    && let Some(past) = self.memory.recap(english, self.turns.is_empty())
                {
                    if self.turns.is_empty() {
                        self.scope.kinds.insert("history");
                    }
                    msg.push_str(&past);
                }
                if mode == Mode::Auto && !drawn.is_empty() {
                    msg.push_str(&format!("屏幕上现在画着：{}\n", drawn.join("；")));
                }
                if mode == Mode::Auto && !during.is_empty() {
                    msg.push_str(&format!(
                        "你还在做「{}」，没做完，用户又说了下面这句。是改主意或补充，就照新的意思接着做；明显不是对你说的，就当没听见，把原来的事做完。\n",
                        during.chars().take(200).collect::<String>()
                    ));
                }
                if !web && !done.is_empty() {
                    msg.push_str(&format!("刚才已经做了：{}\n", done.join("；")));
                }
                for t in prompt::tips(&text, if screen { self.scene.window() } else { "" })
                    .into_iter()
                    .filter(|_| mode == Mode::Auto)
                {
                    // 说过的不再重复。
                    if self.tipped.insert(t) {
                        msg.push_str(&format!("诀窍，{t}\n"));
                    }
                }
                if mode == Mode::Auto && !hint.is_empty() {
                    msg.push_str(&format!(
                        "以前做成过类似的事，仅供参考，以这次的要求和眼前的界面为准：{}\n",
                        hint.chars().take(400).collect::<String>()
                    ));
                }
                let mut msg = self.hide(&msg);
                if screen {
                    msg.push_str(&self.view());
                    msg.push('\n');
                }
                let label = match (mode, english, spoken) {
                    (Mode::Web, true, _) => "Answer in English, at most 60 words. Query: ",
                    (Mode::Web, false, _) => {
                        "请用简体中文直接回答，最多两句、100 字，句末附来源编号。问题："
                    }
                    (_, true, true) => "User (dictated, watch for transcription errors): ",
                    (_, true, false) => "User: ",
                    (_, false, true) => "用户说（听写，可能有同音字，按上文和界面理解）：",
                    (_, false, false) => "用户说：",
                };
                msg.push_str(label);
                msg.push_str(&self.hide(&text));
                let images = if screen { images } else { Vec::new() };
                if !images.is_empty() {
                    self.scope.pictures = self.scope.pictures.saturating_add(1);
                }
                self.turns.push(Turn::User { text: msg, images });
                Value::Null
            }
            Op::Glance {
                text,
                images,
                chart,
            } => {
                // 只能放大已经许可过的那一张。没给这个服务看过画面，就没有东西可放大。
                if images.len() != 1
                    || (!self.local()
                        && !chart
                        && !self.watches
                        && (self.scope.pictures == 0
                            || self.scope.pictures != self.agreed.pictures))
                {
                    return Err("picture_not_shared".into());
                }
                let text = self.hide(&text);
                self.decoder = None;
                self.mode = Mode::Sight;
                self.hands = false;
                self.chart = chart;
                self.turns = vec![Turn::User { text, images }];
                Value::Null
            }
            Op::Observe {
                snapshot,
                window_key,
            } => self.observe(&snapshot, window_key),
            Op::Disclose => {
                let p = self.profile.as_ref().ok_or("还没有选择模型")?;
                json!({
                    "host": p.host(), "model": p.model, "local": p.is_local(),
                    "scope": self.scope.kinds,
                    "windowReview": self.agreed.window_review(&self.scope),
                    "windows": self.scope.windows.iter().map(|(app, title, _)| {
                        if title.is_empty() { app.clone() } else { format!("{app} · {title}") }
                    }).collect::<BTreeSet<_>>(),
                    "files": self.scope.files.iter().map(|(name, _)| name).collect::<BTreeSet<_>>(),
                    "newImage": self.scope.pictures != self.agreed.pictures,
                    "masked": self.veil.tally().into_iter().map(|(k, n)| json!({"kind": k, "count": n})).collect::<Vec<_>>(),
                    "needed": self.needs_consent(),
                })
            }
            Op::Consent { granted } => {
                if granted {
                    self.agreed.clone_from(&self.scope);
                } else {
                    self.agreed = Disclosure::default();
                    (self.trusted, self.watches) = (false, false);
                }
                Value::Null
            }
            Op::Request => {
                let mut quick = None;
                if self.mode == Mode::Sight {
                    // 认一个位置用不着长时间思考。
                    quick = self.profile.clone().map(|mut p| {
                        p.effort = p.effort.map(|_| "low".into());
                        p
                    });
                }
                let p = quick
                    .as_ref()
                    .or(self.profile.as_ref())
                    .ok_or("还没有选择模型")?;
                // 没有许可就造不出请求，平台想发也没有东西可发。
                if self.needs_consent() {
                    return Err("consent_required".into());
                }
                let files = !self.scope.files.is_empty();
                let workbook = self
                    .scope
                    .files
                    .iter()
                    .any(|(name, _)| name.to_ascii_lowercase().ends_with(".xlsx"));
                let (system, tools) = if p.bundled() {
                    crate::compact::projection(
                        self.mode,
                        files,
                        workbook,
                        self.scope.kinds.contains("screen"),
                    )
                } else if self.mode == Mode::Sight && self.chart {
                    (Mode::CHART, Mode::Sight.tools(false, false))
                } else if self.mode == Mode::Ask && self.hands {
                    Mode::hands()
                } else {
                    (self.mode.system(), self.mode.tools(files, workbook))
                };
                let named;
                let tools = if p.bundled() && files && self.scope.files.len() <= 64 {
                    let names = self
                        .scope
                        .files
                        .iter()
                        .map(|(name, _)| name.as_str())
                        .collect::<Vec<_>>();
                    named = crate::compact::named_tools(tools, &names);
                    &named[..]
                } else {
                    tools
                };
                let r = wire::request(p, system, tools, &self.turns);
                self.scene.issue();
                self.issued_sample.clone_from(&self.sample);
                self.decoder = Some(Decoder::new(p));
                // Local envelope only. No consent token or audit metadata is
                // serialized inside the provider's request body or headers.
                let mut envelope = json!(r);
                envelope["authorization"] = Value::from(if p.is_local() {
                    "local"
                } else if self.trusted && self.agreed != self.scope {
                    "standing"
                } else {
                    "session"
                });
                envelope
            }
            Op::Finish => {
                let mut d = self.decoder.take().ok_or("没有正在接收的回复")?;
                let list = d.end();
                let broken = list
                    .iter()
                    .any(|e| matches!(e, Event::End(Stop::Broken(_))));
                let events = self.speak(list);
                let mut calls = Vec::new();
                if !broken {
                    let turn = d.into_turn();
                    if let Turn::Assistant { calls: k, .. } = &turn {
                        for Call { id, name, args } in k {
                            let input = self.open_args(args);
                            calls.push(json!({"id": id, "name": name, "input": input.as_ref().ok(), "why": input.as_ref().err()}));
                        }
                    }
                    // Keep the image until a successful response for transport
                    // retries. Never replay an approved capture on later turns.
                    for old in &mut self.turns {
                        if let Turn::User { images, .. } | Turn::Results { images, .. } = old {
                            images.clear();
                        }
                    }
                    self.turns.push(turn);
                }
                json!({"events": events, "calls": calls})
            }
            Op::Abort => {
                self.decoder = None;
                self.close_calls("用户叫停了，没有执行。");
                Value::Null
            }
            Op::Bind { step } => {
                let mut bound = self.bind(&step)?;
                if let Some(sample) = &self.sample {
                    bound["sample"] = json!(sample);
                    if let Some(issued) = &self.issued_sample {
                        bound["issuedSample"] = json!(issued);
                        if let Some(id) = bound["target"]["id"].as_str() {
                            bound["issuedRaw"] = json!(self.scene.issued_raw(id));
                        }
                        if bound["params"]["onto"].is_string() {
                            bound["issuedOnto"] = json!(self.scene.issued_raw(s(&step, "onto")));
                        }
                    }
                }
                if bound["verb"] == "point" {
                    self.pointed = true;
                }
                bound
            }
            Op::Results {
                items,
                images,
                progressed,
                screen,
            } => {
                if matches!(self.mode, Mode::Ask | Mode::Web | Mode::Sight)
                    && (screen || !images.is_empty())
                {
                    return Err("screen_not_allowed".into());
                }
                self.scene
                    .receive_matches(|text| items.iter().any(|i| !i.error && i.text == text));
                let mut items: Vec<Outcome> = items
                    .into_iter()
                    .map(|i| Outcome {
                        text: self.hide(&i.text),
                        id: i.id,
                        error: i.error,
                    })
                    .collect();
                if screen {
                    let view = self.view();
                    if let Some(last) = items.last_mut() {
                        last.text.push('\n');
                        last.text.push_str(&view);
                    }
                }
                if !images.is_empty() {
                    self.mark_window();
                    self.scope.pictures = self.scope.pictures.saturating_add(1);
                    self.scope.kinds.insert("image");
                }
                self.stall = if progressed { 0 } else { self.stall + 1 };
                self.turns.push(Turn::Results { items, images });
                json!({"halt": self.stall >= STALL, "cost": self.cost})
            }
            Op::Find { query } => {
                self.mark_window();
                let found = self.scene.lookup(&query);
                // 控件里没有的，菜单里也许有。结果原样交给调用方，编号登记不受影响。
                let q = query.trim().to_lowercase();
                let items: Vec<&str> = if q.is_empty() || self.menus.0 != self.scene.app() {
                    Vec::new()
                } else {
                    self.menus
                        .1
                        .iter()
                        .filter(|l| l.to_lowercase().contains(&q))
                        .map(String::as_str)
                        .take(4)
                        .collect()
                };
                if items.is_empty() || !found.starts_with("没有找到") {
                    json!(found)
                } else {
                    json!(format!("{found}。菜单里有：\n{}", items.join("\n")))
                }
            }
            Op::Learn { said, moves } => json!(self.habits.learn(&said, &moves)),
            Op::Recall { said, apps } => match self.habits.recall(&said, &apps) {
                Some((h, moves)) => json!({"id": h.id, "example": h.example, "moves": moves}),
                None => Value::Null,
            },
            Op::Locate { look } => json!(self.scene.locate(&look)),
            Op::Habits => json!(self.habits),
            Op::LoadHabits { habits } => {
                self.habits = habits;
                Value::Null
            }
            Op::Forget { id } => {
                self.habits.forget(&id);
                Value::Null
            }
            Op::Score { id, ok } => {
                self.habits.score(&id, ok);
                Value::Null
            }
            Op::Explain { status, body } => {
                let (text, again) = wire::explain(status, &body);
                json!({"text": text, "again": again})
            }
        })
    }

    /// 严格解析参数，并把代号换回真实内容。
    fn open_args(&self, raw: &str) -> Result<Value, String> {
        let raw = if raw.trim().is_empty() { "{}" } else { raw };
        let v: Value = serde_json::from_str(raw)
            .map_err(|_| "参数不是完整的 JSON，没有执行。请重新给出。".to_owned())?;
        if !v.is_object() {
            return Err("参数应当是一个对象，没有执行。".into());
        }
        self.reveal(v)
    }

    fn reveal(&self, v: Value) -> Result<Value, String> {
        Ok(match v {
            Value::String(t) => Value::String(
                self.veil
                    .show(&t)
                    .map_err(|c| format!("没有 {c} 这个代号，没有执行。"))?,
            ),
            Value::Array(a) => Value::Array(
                a.into_iter()
                    .map(|x| self.reveal(x))
                    .collect::<Result<_, _>>()?,
            ),
            Value::Object(o) => Value::Object(
                o.into_iter()
                    .map(|(k, x)| Ok::<_, String>((k, self.reveal(x)?)))
                    .collect::<Result<_, _>>()?,
            ),
            other => other,
        })
    }

    /// 把模型说的一步变成核心认识的动作。目标的名字以界面为准，不以模型的说法为准。
    fn bind(&self, step: &Map<String, Value>) -> Result<Value, String> {
        let Value::Object(step) = self.reveal(Value::Object(step.clone()))? else {
            return Err("步骤格式不对".into());
        };
        if !self.mode.allows_step(s(&step, "do"), &self.goal) {
            return Err("action_not_allowed".into());
        }
        if self.pointed && s(&step, "do") == "key" {
            return Err("Point does not change keyboard focus. Wait for new user input.".into());
        }
        let mut params: BTreeMap<&str, String> = BTreeMap::new();
        let target = |need: bool| -> Result<Option<Bound>, String> {
            let id = s(&step, "target");
            if id.is_empty() {
                return if need {
                    Err("没有给出 target".into())
                } else {
                    Ok(None)
                };
            }
            let b = self
                .scene
                .describe(id)
                .ok_or_else(|| format!("{id} 已经不在界面上了"))?;
            if b.enabled && !b.secret && !self.scene.published(id) {
                return Err("target_outside_request".into());
            }
            if b.enabled {
                Ok(Some(b))
            } else {
                Err(format!("{id}「{}」现在不可用", b.label))
            }
        };
        let must = |k: &'static str| -> Result<String, String> {
            let v = s(&step, k);
            if v.is_empty() {
                Err(format!("没有给出 {k}"))
            } else {
                Ok(v.to_owned())
            }
        };
        let short = |t: &str| {
            let one: String = t
                .chars()
                .map(|c| if c == '\n' { ' ' } else { c })
                .take(18)
                .collect();
            if t.chars().count() > 18 {
                format!("{one}…")
            } else {
                one
            }
        };
        let (verb, bound, title) = match s(&step, "do") {
            "open_app" => {
                let app = must("app")?;
                params.insert("app", app.clone());
                ("open_app", None, format!("打开{app}"))
            }
            "quit_app" => {
                let app = must("app")?;
                params.insert("app", app.clone());
                ("quit_app", None, format!("退出{app}"))
            }
            "open_url" => {
                let url = must("url")?;
                if !(url.starts_with("https://") || url.starts_with("http://")) {
                    return Err("只能打开 http 或 https 网址".into());
                }
                let host = url
                    .split("://")
                    .nth(1)
                    .unwrap_or_default()
                    .split(['/', '?', '#'])
                    .next()
                    .unwrap_or_default()
                    .to_owned();
                // 网址也能把数据带出去。用户没提过这个地方、又带着长参数时，先问一句。
                // 认注册的那一段：google.evil.example 说到底是 evil。
                let host = host.to_lowercase();
                let parts: Vec<&str> = host.split('.').collect();
                let shared =
                    |p: &str| matches!(p, "com" | "net" | "org" | "gov" | "edu" | "co" | "ac");
                let at = if parts.len() > 2 && shared(parts[parts.len() - 2]) {
                    3
                } else {
                    2
                };
                let name = parts.len().checked_sub(at).map_or("", |i| parts[i]);
                let asked = name.len() > 1 && self.goal.to_lowercase().contains(name);
                params.insert("origin", if asked { "user" } else { "model" }.into());
                params.insert("url", url);
                ("launch_url", None, format!("打开 {host}"))
            }
            kind @ ("click" | "drag") => {
                // 指着画面上的一处点。是什么控件由平台按位置去问，风险也按问到的真名算。
                let spot = pair(step.get("at"));
                let b = target(spot.is_none())?;
                if fuyacontrol::draft::limits(&self.goal).no_submit
                    && (spot.is_some()
                        || b.as_ref().is_none_or(|n| n.role != "AXButton")
                        || ["button", "times", "hold", "to", "onto"]
                            .iter()
                            .any(|k| step.contains_key(*k)))
                {
                    return Err("draft_requires_single_button".into());
                }
                let drag = kind == "drag";
                if drag {
                    // 拖到哪里也要说得出来：名字一起过闸门，拖进废纸篓就是删除。
                    let to = s(&step, "onto");
                    let known = self.scene.published(to).then(|| self.scene.describe(to));
                    match (known.flatten(), pair(step.get("to"))) {
                        (Some(into), _) if !into.secret => {
                            params.insert("onto", into.raw.to_string());
                            params.insert("onto_name", into.label);
                        }
                        (None, Some((x, y))) => {
                            params.insert("to_x", format!("{x}"));
                            params.insert("to_y", format!("{y}"));
                            params.insert("onto_name", to.chars().take(60).collect());
                        }
                        _ if to.is_empty() => return Err("drag 要给出 onto 或 to".into()),
                        _ => return Err(format!("{to} 已经不在界面上了")),
                    }
                } else if s(&step, "button") == "right" {
                    params.insert("button", "right".into());
                }
                if let (None, Some((x, y))) = (&b, spot) {
                    params.insert("x", format!("{x}"));
                    params.insert("y", format!("{y}"));
                    params.insert("note", s(&step, "text").chars().take(60).collect());
                }
                let name = b
                    .as_ref()
                    .map(|b| b.label.clone())
                    .filter(|l| !l.is_empty())
                    .or_else(|| params.get("note").filter(|n| !n.is_empty()).cloned())
                    .unwrap_or_else(|| "没有名字的控件".into());
                let plain = !drag && !params.contains_key("button");
                let long = hold(&step).filter(|_| plain);
                let twice =
                    plain && long.is_none() && step.get("times").and_then(Value::as_u64) == Some(2);
                let what = match (long.is_some(), twice) {
                    _ if drag => "拖动",
                    _ if !plain => "右键点",
                    (true, _) => "按住",
                    (_, true) => "双击",
                    _ => "点击",
                };
                if twice {
                    params.insert("times", "2".into());
                }
                if let Some(ms) = long {
                    params.insert("hold", ms.to_string());
                }
                // 画面上认出来的字没有控件可核对，默认要用户确认。
                // 只有用户自己说出了这几个字，才按普通点击对待；名字里的风险照样拦。
                if b.as_ref().is_some_and(|b| b.role == VISUAL) {
                    let spoken = name.chars().count() > 1
                        && self.goal.to_lowercase().contains(&name.to_lowercase());
                    params.insert("grounding", if spoken { "named" } else { "visual" }.into());
                }
                ("click", b, format!("{what}「{}」", short(&name)))
            }
            "type" => {
                let text = step.get("text").and_then(Value::as_str).unwrap_or_default();
                params.insert("text", text.to_owned());
                let native = self.profile.as_ref().is_some_and(Profile::bundled);
                if (self.pointed || native) && s(&step, "target").is_empty() {
                    return Err(
                        "Point does not focus a field. Set target to its exact e-ID before typing."
                            .into(),
                    );
                }
                let form = self.mode == Mode::Form;
                if form && (text.len() > 1024 || text.chars().any(char::is_control)) {
                    return Err("invalid_field_value".into());
                }
                let into = target(form)?;
                if into
                    .clone()
                    .or_else(|| self.scene.focus())
                    .is_some_and(|b| b.secret)
                {
                    return Err("这是密码框。请用户自己输入，不要代填".into());
                }
                if into.is_none() && !self.scene.published_focus() {
                    return Err("target_outside_request".into());
                }
                if form || step.get("replace").and_then(Value::as_bool) == Some(true) {
                    params.insert("replace", "true".into());
                }
                ("type", into, format!("输入「{}」", short(text)))
            }
            "key" => {
                let key = must("key")?.to_lowercase().replace(' ', "");
                let into = self.scene.focus();
                params.insert(
                    "into",
                    into.as_ref()
                        .map(|b| {
                            format!("{} {} {}", b.role, b.label, b.ident)
                                .trim()
                                .to_owned()
                        })
                        .unwrap_or_default(),
                );
                let long = hold(&step);
                let what = if long.is_some() { "按住" } else { "按下" };
                if let Some(ms) = long {
                    params.insert("hold", ms.to_string());
                }
                let title = format!("{what} {key}");
                params.insert("key", key);
                ("press_key", None, title)
            }
            "scroll" => {
                let d = must("direction")?;
                // 一个窗口里常有好几块各滚各的，说了是哪一块就只滚那一块。
                let within = target(false)?;
                if let (None, Some((x, y))) = (&within, pair(step.get("at"))) {
                    params.insert("x", format!("{x}"));
                    params.insert("y", format!("{y}"));
                }
                let (dir, amount) = match d.as_str() {
                    "up" => ("up", "page"),
                    "left" => ("left", "page"),
                    "right" => ("right", "page"),
                    "top" => ("up", "end"),
                    "bottom" => ("down", "end"),
                    _ => ("down", "page"),
                };
                params.insert("direction", dir.into());
                params.insert("amount", amount.into());
                let title = match dir {
                    "up" => "向上滚动",
                    "left" => "向左滚动",
                    "right" => "向右滚动",
                    _ => "向下滚动",
                };
                ("scroll", within, title.into())
            }
            "menu" => {
                let path = must("menu")?;
                params.insert("path", path.clone());
                ("invoke_menu", None, format!("菜单「{}」", short(&path)))
            }
            "window" => {
                let how = must("size_to")?;
                let title = match how.as_str() {
                    "smaller" => "把窗口调小",
                    "larger" => "把窗口调大",
                    "half" => "把窗口缩到一半",
                    "fill" => "让窗口铺满屏幕",
                    "left" => "把窗口放到左半屏",
                    "right" => "把窗口放到右半屏",
                    "center" => "把窗口居中",
                    _ => return Err(format!("窗口不能调成 {how}")),
                };
                params.insert("how", how);
                ("arrange_window", None, title.into())
            }
            "point" => {
                let b = target(true)?;
                let note = s(&step, "text");
                params.insert("note", note.to_owned());
                let name = b.as_ref().map(|b| b.label.clone()).unwrap_or_default();
                let shown = if note.is_empty() { &name } else { note };
                ("point", b, format!("指给你看「{}」", short(shown)))
            }
            "draw" => {
                let shape = must("shape")?;
                if !SHAPES.contains(&shape.as_str()) {
                    return Err(format!("不会画 {shape}，用 path 自己给出笔画"));
                }
                let near = target(false)?;
                let number =
                    |v: Option<&Value>| v.and_then(Value::as_f64).filter(|n| n.is_finite());
                for (key, slots) in [("at", ["x", "y"]), ("to", ["x2", "y2"])] {
                    let pair = step.get(key).and_then(Value::as_array);
                    if let Some(pair) = pair {
                        let (Some(x), Some(y)) = (number(pair.first()), number(pair.get(1))) else {
                            return Err(format!("{key} 应当是 [x, y]"));
                        };
                        params.insert(slots[0], format!("{:.1}", x.clamp(0.0, CANVAS.0)));
                        params.insert(slots[1], format!("{:.1}", y.clamp(0.0, CANVAS.1)));
                    }
                }
                if let Some(size) = number(step.get("size")) {
                    params.insert("size", format!("{:.1}", size.clamp(20.0, CANVAS.1)));
                }
                for key in ["color", "name"] {
                    let v = s(&step, key);
                    if !v.is_empty() {
                        params.insert(key, v.chars().take(24).collect());
                    }
                }
                let text = s(&step, "text");
                if shape == "text" && text.is_empty() {
                    return Err("写字要给出 text".into());
                }
                if !text.is_empty() {
                    params.insert("text", text.chars().take(600).collect());
                }
                if shape == "path" {
                    params.insert("strokes", strokes(step.get("strokes"))?);
                }
                let called = s(&step, "name");
                let title = if shape == "text" {
                    format!("写「{}」", short(text))
                } else if called.is_empty() {
                    "在屏幕上画".into()
                } else {
                    format!("画{}", short(called))
                };
                params.insert("shape", shape);
                ("draw", near, title)
            }
            "erase" => {
                params.insert("name", s(&step, "name").to_owned());
                ("erase", None, "擦掉画的".into())
            }
            "wait" => {
                let ms = step
                    .get("ms")
                    .and_then(Value::as_u64)
                    .unwrap_or(500)
                    .min(3000);
                params.insert("ms", ms.to_string());
                ("wait", None, "等一等".into())
            }
            other => return Err(format!("不认识的动作 {other}")),
        };
        if matches!(verb, "type" | "click" | "point") {
            let focus = (verb == "type" && bound.is_none())
                .then(|| self.scene.focus())
                .flatten();
            let text = params.get("text").map_or("", String::as_str);
            if let Some(target) = bound.as_ref().or(focus.as_ref())
                && let Some(question) =
                    self.scene
                        .clarify(verb, target, &self.goal, text, self.mode == Mode::Form)
            {
                return Ok(question);
            }
            if verb == "type" && text.is_empty() {
                return Err("没有给出 text".into());
            }
        }
        let look = bound.as_ref().and_then(|b| self.scene.look(&b.id));
        Ok(json!({"verb": verb, "target": bound, "look": look, "params": params, "title": title}))
    }
}

/// 按住多久。太短等于普通的一下，太长没有意义。
/// 一对坐标。约定是 0 到 1000；有的模型按像素回答，由看得见窗口的平台换算。
fn pair(v: Option<&Value>) -> Option<(f64, f64)> {
    let a = v?.as_array()?;
    let n = |i: usize| {
        a.get(i)
            .and_then(Value::as_f64)
            .filter(|n| (0.0..=20_000.0).contains(n))
    };
    Some((n(0)?, n(1)?))
}

fn hold(step: &Map<String, Value>) -> Option<u64> {
    step.get("hold")
        .and_then(Value::as_u64)
        .filter(|ms| *ms >= 200)
        .map(|ms| ms.min(5000))
}

/// 平台把画面上认出来的文字标成这个角色。
const VISUAL: &str = "AXVisualText";
/// 画布的单位。平台按比例放进屏幕，圆不会变成椭圆。
const CANVAS: (f64, f64) = (1600.0, 1000.0);
const SHAPES: [&str; 10] = [
    "heart", "star", "circle", "box", "arrow", "line", "check", "cross", "text", "path",
];

/// 自由笔画：每笔一串 x、y。总量有上限，写坏了就整步不画，不画半截。
fn strokes(v: Option<&Value>) -> Result<String, String> {
    let bad = || "strokes 应当是 [[x, y, x, y, …], …]".to_owned();
    let list = v.and_then(Value::as_array).ok_or_else(bad)?;
    if list.is_empty() || list.len() > 48 {
        return Err("一次画 1 到 48 笔".into());
    }
    let mut total = 0;
    let mut out = Vec::with_capacity(list.len());
    for stroke in list {
        let flat: Vec<f64> = stroke
            .as_array()
            .ok_or_else(bad)?
            .iter()
            // 有的模型会写成 [[x, y], [x, y]]，意思一样。
            .flat_map(|p| match p {
                Value::Array(pair) => pair.iter().map(Value::as_f64).collect::<Vec<_>>(),
                other => vec![other.as_f64()],
            })
            .collect::<Option<_>>()
            .ok_or_else(bad)?;
        if flat.len() < 4 || !flat.len().is_multiple_of(2) || flat.iter().any(|n| !n.is_finite()) {
            return Err(bad());
        }
        total += flat.len();
        if total > 4000 {
            return Err("笔画太多，分几次画".into());
        }
        out.push(
            flat.as_chunks::<2>()
                .0
                .iter()
                .flat_map(|p| [p[0].clamp(0.0, CANVAS.0), p[1].clamp(0.0, CANVAS.1)])
                .collect::<Vec<_>>(),
        );
    }
    Ok(json!(out).to_string())
}
