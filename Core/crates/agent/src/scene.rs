//! 界面感知。把几千个控件的原始树，变成模型读得完、又认得准的几十行。
//!
//! - **编号稳定**：同一个控件无论界面怎么刷新都是同一个编号，模型上一步说的 e12，下一步还是它。
//! - **只说变化**：第二次起只发新增、改变和消失的部分。既省字数，也让前文一字不变，缓存持续命中。
//! - **超出预算就取舍**：按与目标的相关程度挑选，并写明还有多少没列出，绝不假装看全了。

use std::collections::{HashMap, HashSet};
use std::fmt::Write;

use serde::{Deserialize, Serialize};

mod grounding;
mod published;
use published::Publication;

/// 平台送来的原始控件。`parent` 是它在同一数组里的下标。
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Raw {
    pub role: String,
    pub label: String,
    pub value: String,
    /// 开发者给控件起的内部名字，不随界面语言变化。
    pub ident: String,
    pub enabled: bool,
    pub press: bool,
    pub edit: bool,
    pub focused: bool,
    /// 密码框。内容从不读出。
    pub secret: bool,
    /// 是否落在窗口可见范围内。
    pub shown: bool,
    pub parent: Option<usize>,
    /// 在窗口里的位置：左、上、宽、高，横纵各按 1000 算。
    pub place: Option<[u16; 4]>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Snapshot {
    pub app: String,
    pub window: String,
    pub elements: Vec<Raw>,
    /// 平台限时扫描，没有扫完。
    pub partial: bool,
}

/// 可以跨会话保存的目标描述：不靠编号，靠长相和位置。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Look {
    pub role: String,
    pub label: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub within: String,
}

#[derive(Debug, Clone, PartialEq)]
struct Node {
    id: u32,
    raw: usize,
    role: String,
    label: String,
    ident: String,
    value: String,
    within: String,
    enabled: bool,
    press: bool,
    edit: bool,
    focused: bool,
    shown: bool,
    modal: bool,
    secret: bool,
    place: Option<[u16; 4]>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Cost {
    /// 全量发送要多少，与实际发了多少。按字数估算。
    pub full: usize,
    pub sent: usize,
}

#[derive(Debug, Clone, Default)]
pub struct Scene {
    next: u32,
    /// 每个窗口各自的编号表。切走再切回来，编号不变。
    ids: HashMap<u64, u32>,
    nodes: Vec<Node>,
    app: String,
    window: String,
    partial: bool,
    /// 上一次真正写给模型看的内容：编号到那一行。
    told: HashMap<u32, String>,
    publication: Publication,
    told_window: (String, String),
    place: Option<u64>,
}

fn hash(parts: &[&str], seed: u64) -> u64 {
    let mut h = seed ^ 0xcbf2_9ce4_8422_2325;
    for p in parts {
        for b in p.bytes().chain([0x1f]) {
            h = (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3);
        }
    }
    h
}

/// 汉字约一字一个，其余约四个字符一个。只用来分配预算。
pub fn weigh(s: &str) -> usize {
    if s.is_ascii() {
        return s.len() / 4 + 1;
    }
    let (mut wide, mut thin) = (0, 0);
    for c in s.chars() {
        if c.is_ascii() { thin += 1 } else { wide += 1 }
    }
    wide + thin / 4 + 1
}

fn role_name(r: &str) -> &str {
    match r {
        "AXButton" | "AXMenuButton" | "AXPopUpButton" | "AXDisclosureTriangle" => "按钮",
        "AXTextField" | "AXTextArea" | "AXComboBox" | "AXSearchField" => "输入框",
        "AXCheckBox" | "AXSwitch" | "AXToggle" => "勾选",
        "AXRadioButton" => "单选",
        "AXLink" => "链接",
        "AXStaticText" => "文字",
        "AXVisualText" => "画面文字",
        "AXHeading" => "标题",
        "AXImage" => "图片",
        "AXMenuItem" => "菜单项",
        "AXTab" => "标签页",
        "AXRow" | "AXCell" | "AXOutlineRow" => "行",
        "AXSlider" | "AXIncrementor" => "滑块",
        "AXSheet" | "AXDialog" => "对话框",
        "AXList" | "AXTable" | "AXOutline" => "列表",
        "AXToolbar" => "工具栏",
        _ => "控件",
    }
}

/// `sendButton`、`send_button` 都读作 `send button`。系统自动起的名字没有意义，不用。
fn humanize(ident: &str) -> String {
    if ident.starts_with("_NS") || ident.chars().filter(char::is_ascii_digit).count() > 4 {
        return String::new();
    }
    let mut out = String::new();
    let mut low = false;
    for c in ident.chars() {
        if c.is_uppercase() && low {
            out.push(' ');
        }
        low = c.is_lowercase();
        if c.is_alphanumeric() {
            out.extend(c.to_lowercase());
        } else {
            out.push(' ');
        }
    }
    clip(&out, 40)
}

fn clip(s: &str, n: usize) -> String {
    let one = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if one.chars().count() <= n {
        return one;
    }
    let mut out: String = one.chars().take(n).collect();
    out.push('…');
    out
}

type Pair = (char, char);
fn pairs(s: &str) -> impl Iterator<Item = Pair> + '_ {
    let mut previous = None;
    s.chars()
        .flat_map(char::to_lowercase)
        .filter(|c| c.is_alphanumeric())
        .filter_map(move |c| previous.replace(c).map(|p| (p, c)))
}

struct Relevance {
    terms: HashSet<Pair>,
    hits: HashSet<Pair>,
}
impl Relevance {
    fn new(query: &str) -> Self {
        Self {
            terms: pairs(query).collect(),
            hits: HashSet::new(),
        }
    }
    /// Reuse one small set. Only terms from the utterance can score and
    /// repeating a term never buys more space in the context.
    fn count(&mut self, text: &str, limit: usize) -> usize {
        if self.terms.is_empty() {
            return 0;
        }
        self.hits.clear();
        for pair in pairs(text) {
            if self.terms.contains(&pair) && self.hits.insert(pair) && self.hits.len() >= limit {
                break;
            }
        }
        self.hits.len()
    }
}

impl Node {
    fn line(&self) -> String {
        let mut s = format!("e{} {}", self.id, role_name(&self.role));
        if !self.label.is_empty() {
            let _ = write!(
                s,
                " {}",
                clip(&self.label, if self.press || self.edit { 60 } else { 160 })
            );
        }
        if !self.value.is_empty() && self.value != self.label {
            let _ = write!(s, " = {}", clip(&self.value, 160));
        }
        if !self.enabled {
            s.push_str(" (不可用)");
        }
        if self.focused {
            s.push_str(" (焦点)");
        }
        s
    }

    /// 位置。同名的、没名字的控件，靠它才分得清哪个管整个应用、哪个只管这一页。
    /// 滚动一下位置全变，不算内容变化，所以不写进用来比对的那一行。
    fn spot(&self) -> String {
        let Some([x, y, w, h]) = self.place.filter(|_| self.acts()) else {
            return String::new();
        };
        let (cx, cy) = (x.saturating_add(w / 2), y.saturating_add(h / 2));
        if self.edit {
            format!(" @{cx},{cy} 宽{w}")
        } else {
            format!(" @{cx},{cy}")
        }
    }

    fn acts(&self) -> bool {
        self.press || self.edit
    }
}

impl Scene {
    /// 收下一次观察。返回与上次相比控件层面是否有变化。
    pub fn update(&mut self, snap: &Snapshot) -> bool {
        self.observe(snap, "")
    }

    /// Keep stable IDs for a window, without lending them to a sibling
    /// document that happens to share its title or accessibility hierarchy.
    pub(crate) fn observe(&mut self, snap: &Snapshot, window_key: &str) -> bool {
        let raws = &snap.elements;
        let mut kids: Vec<Vec<usize>> = vec![Vec::new(); raws.len()];
        let mut protected = Vec::with_capacity(raws.len());
        for (i, r) in raws.iter().enumerate() {
            let parent = r.parent.filter(|p| *p < i);
            let secret = r.secret
                || parent
                    .and_then(|p| protected.get(p))
                    .copied()
                    .unwrap_or(false);
            protected.push(secret);
            if r.shown
                && !secret
                && !r.edit
                && let Some(k) = parent.and_then(|p| kids.get_mut(p))
            {
                k.push(i);
            }
        }
        let texts = |i: usize| -> String {
            // 网页和 Electron 的按钮自己常常没有名字，名字在里面的文字上。
            let (mut stack, mut out, mut seen) = (vec![i], Vec::new(), 0);
            while let Some(j) = stack.pop() {
                seen += 1;
                if seen > 24 || out.len() >= 3 {
                    break;
                }
                for &k in kids.get(j).into_iter().flatten().rev() {
                    stack.push(k);
                }
                if let Some(r) = raws.get(j).filter(|r| {
                    j != i
                        && !r.secret
                        && !r.edit
                        && r.shown
                        && matches!(
                            r.role.as_str(),
                            "AXStaticText" | "AXCell" | "AXHeading" | "AXImage" | "AXLink"
                        )
                }) {
                    let t = if r.label.is_empty() {
                        &r.value
                    } else {
                        &r.label
                    };
                    if !t.trim().is_empty() {
                        out.push(t.trim().to_owned());
                    }
                }
            }
            out.join(" ")
        };

        let place = hash(&[&snap.app, window_key], 7);
        if self.place != Some(place) {
            self.told.clear();
            self.publication.forget();
        }
        let same_place = self.place == Some(place);
        self.place = Some(place);
        // Keep recently used numbering without a session-long dictionary of
        // every document. Never reissue a discarded number to a new target.
        if self.ids.len() > 65_536 {
            let alive: HashSet<u32> = self.nodes.iter().map(|n| n.id).collect();
            self.ids.retain(|_, id| alive.contains(id));
        }
        let mut keys: Vec<u64> = Vec::with_capacity(raws.len());
        let mut twins: HashMap<u64, u32> = HashMap::new();
        // 沿途带下去的信息：最近一个有名字的容器、是否在对话框里、是否已被上层按钮的名字包含。
        let mut trail: Vec<(String, bool, bool)> = Vec::with_capacity(raws.len());
        let mut nodes: Vec<Node> = Vec::new();
        for (i, r) in raws.iter().enumerate() {
            let up = r.parent.filter(|p| *p < i);
            let above = up.and_then(|p| keys.get(p).copied()).unwrap_or(place);
            let (within, modal, eaten) = up.and_then(|p| trail.get(p).cloned()).unwrap_or_default();
            let secret = protected[i];
            // Preserve array positions and the inherited container chain,
            // without putting offscreen content in prompts, lookup or replay.
            if !r.shown && !r.focused {
                keys.push(hash(&[&r.role], above));
                trail.push((within, modal, eaten));
                continue;
            }
            let mut label = if secret || !r.shown {
                String::new()
            } else if r.label.trim().is_empty() && r.press && !r.edit {
                texts(i)
            } else {
                r.label.trim().to_owned()
            };
            // 只有图标的按钮：用开发者起的内部名字，好认，风险规则也看得见。
            if label.is_empty() && r.press && !r.edit && !secret && r.shown {
                label = humanize(&r.ident);
            }
            // A reusable identifier is not the record identity. Include both
            // the current label and the parent chain, never editable values.
            let ident = if secret { "" } else { &r.ident };
            let base = hash(&[&r.role, ident, &label], above);
            let nth = twins.entry(base).or_insert(0);
            *nth += 1;
            let key = hash(&[&nth.to_string()], base);
            keys.push(key);

            let container = matches!(
                r.role.as_str(),
                "AXSheet"
                    | "AXDialog"
                    | "AXList"
                    | "AXTable"
                    | "AXOutline"
                    | "AXRow"
                    | "AXOutlineRow"
                    | "AXToolbar"
                    | "AXGroup"
                    | "AXWebArea"
                    | "AXScrollArea"
                    | "AXWindow"
            );
            let modal = modal || matches!(r.role.as_str(), "AXSheet" | "AXDialog");
            let here = if container && !label.is_empty() {
                clip(&label, 24)
            } else {
                within.clone()
            };
            trail.push((here, modal, eaten || (r.press && !label.is_empty())));

            let value = if secret {
                "（密码，不读取）".to_owned()
            } else {
                r.value.trim().to_owned()
            };
            let text = matches!(r.role.as_str(), "AXStaticText" | "AXHeading");
            if text && label.is_empty() {
                label.clone_from(&value);
            }
            let useful = r.press
                || r.edit
                || (text && !label.is_empty() && !eaten)
                || (r.focused && !container);
            if !useful || (r.press && !r.edit && label.is_empty() && value.is_empty()) {
                continue;
            }
            let next = &mut self.next;
            let id = *self.ids.entry(key).or_insert_with(|| {
                *next += 1;
                *next
            });
            nodes.push(Node {
                id,
                raw: i,
                value: if text { String::new() } else { value },
                role: r.role.clone(),
                label,
                ident: ident.to_owned(),
                within,
                modal,
                enabled: r.enabled,
                press: r.press,
                edit: r.edit,
                focused: r.focused,
                shown: r.shown,
                secret,
                place: r.place,
            });
        }
        let same = same_place
            && self.partial == snap.partial
            && self.app == snap.app
            && self.window == snap.window
            && self.nodes.len() == nodes.len()
            && self.nodes.iter().zip(&nodes).all(|(a, b)| {
                a.id == b.id
                    && a.label == b.label
                    && a.value == b.value
                    && a.within == b.within
                    && a.role == b.role
                    && a.ident == b.ident
                    && (
                        a.enabled, a.focused, a.press, a.edit, a.shown, a.secret, a.modal,
                    ) == (
                        b.enabled, b.focused, b.press, b.edit, b.shown, b.secret, b.modal,
                    )
            });
        self.nodes = nodes;
        self.app.clone_from(&snap.app);
        self.window.clone_from(&snap.window);
        self.partial = snap.partial;
        !same
    }

    /// 写给模型看。`goal` 决定装不下时先留哪些。
    pub fn tell(&mut self, goal: &str, budget: usize) -> (String, Cost) {
        let (picked, left) = self.pick(goal, budget);
        let head = format!("{} · {}", self.app, clip(&self.window, 80));
        let mut whole = String::new();
        let mut near = String::new();
        for (n, line) in &picked {
            if n.within != near {
                near.clone_from(&n.within);
                if !near.is_empty() {
                    let _ = writeln!(whole, "[{near}]");
                }
            }
            let _ = writeln!(whole, "{line}{}", n.spot());
        }
        let full = weigh(&whole);
        let place = (self.app.clone(), self.window.clone());
        let mut body = whole;
        let mut kind = "全部";
        let alive: HashSet<u32> = self
            .nodes
            .iter()
            .filter(|n| n.shown)
            .map(|n| n.id)
            .collect();
        if self.told_window == place && !self.told.is_empty() {
            let mut diff = String::new();
            let mut near = "";
            for (node, l) in &picked {
                let mark = match self.told.get(&node.id) {
                    None => "+",
                    Some(old) if old != l => "~",
                    _ => continue,
                };
                if node.within != near {
                    near = &node.within;
                    if !near.is_empty() && near != self.window {
                        let _ = writeln!(diff, "[{near}]");
                    }
                }
                let _ = writeln!(diff, "{mark} {l}{}", node.spot());
            }
            let mut gone: Vec<u32> = self
                .told
                .keys()
                .filter(|id| !alive.contains(id))
                .copied()
                .collect();
            gone.sort_unstable();
            if !gone.is_empty() {
                let _ = writeln!(
                    diff,
                    "- {}",
                    gone.iter()
                        .map(|g| format!("e{g}"))
                        .collect::<Vec<_>>()
                        .join(" ")
                );
            }
            if diff.is_empty() {
                (body, kind) = ("没有变化\n".into(), "变化");
            } else if weigh(&diff) * 10 < full * 7 {
                (body, kind) = (diff, "变化");
            }
        }
        let exposed = picked.iter().map(|(n, _)| Publication::entry(n)).collect();
        let now: Vec<_> = picked.into_iter().map(|(n, l)| (n.id, l)).collect();
        // A change to the query or budget may omit a still visible control.
        if self.told_window != place {
            self.told.clear();
            self.publication.forget();
        }
        self.told.retain(|id, _| alive.contains(id));
        self.told.extend(now);
        self.publication.tell(&alive, exposed);
        self.told_window = place;
        let mut tail = String::new();
        if left > 0 {
            let _ = writeln!(tail, "（另有 {left} 个没有列出，用 look 的 find 查找）");
        }
        if self.partial {
            tail.push_str("（界面太大，没有扫描完）\n");
        }
        // 屏幕上的字不能伪造出结束标记。
        let body = body.replace("</screen", "<\u{200b}/screen");
        let text = format!(
            "<screen 窗口=\"{}\" 内容=\"{kind}\">\n{body}{tail}</screen>",
            head.replace(['"', '<', '>'], " ")
        );
        let sent = weigh(&text);
        (
            text,
            Cost {
                full: full.max(sent.min(full + 40)),
                sent,
            },
        )
    }

    fn pick(&self, goal: &str, budget: usize) -> (Vec<(&Node, String)>, usize) {
        let visible = self.nodes.iter().filter(|n| n.shown);
        // A small dialog usually fits in full. Spend no time ranking it.
        if self.nodes.len() <= budget / 10 {
            let mut remaining = budget;
            let mut picked = Vec::with_capacity(self.nodes.len());
            let mut near = "";
            let mut complete = true;
            for node in visible.clone() {
                let line = node.line();
                let mut cost = weigh(&line) + weigh(&node.spot()) + 1;
                if near != node.within {
                    near = &node.within;
                    cost += weigh(near) + 1;
                }
                if cost > remaining {
                    complete = false;
                    break;
                }
                remaining -= cost;
                picked.push((node, line));
            }
            if complete {
                return (picked, 0);
            }
        }
        let mut want = Relevance::new(goal);
        let goal = goal.to_lowercase();
        let modal = visible.clone().any(|n| n.modal);
        let mut last_context = "";
        let mut context_bonus = 0;
        let mut order: Vec<_> = self
            .nodes
            .iter()
            .enumerate()
            .filter(|(_, n)| n.shown)
            .map(|(i, n)| {
                let mut score = i64::try_from(want.count(&n.label, 6)).unwrap_or(0) * 18;
                if last_context != n.within {
                    last_context = &n.within;
                    context_bonus = if !last_context.is_empty()
                        && last_context != self.window
                        && grounding::mentions(&goal, &last_context.to_lowercase())
                    {
                        90
                    } else {
                        0
                    };
                }
                score += context_bonus;
                if n.focused {
                    score += 120;
                }
                if modal && n.modal {
                    score += 90;
                }
                score += if n.edit {
                    45
                } else if n.press {
                    30
                } else {
                    0
                };
                score -= i64::try_from(weigh(&n.label) / 12).unwrap_or(0);
                (std::cmp::Reverse(score), i)
            })
            .collect();
        order.sort_unstable();
        let count = order.len();
        let mut picked = Vec::new();
        let mut remaining = budget;
        // Rank entire records, including the cost of the contextual heading.
        // Keep the original screen order for the model, even after scoring.
        for (_, i) in order {
            if remaining < 3 {
                break;
            }
            let Some(node) = self.nodes.get(i) else {
                continue;
            };
            let context = if !node.within.is_empty() {
                weigh(&node.within) + 1
            } else {
                0
            };
            if remaining < 3 + context {
                continue;
            }
            let line = node.line();
            let cost = weigh(&line) + weigh(&node.spot()) + context + 1;
            if cost <= remaining {
                picked.push((node, line));
                remaining -= cost;
            }
        }
        picked.sort_unstable_by_key(|(node, _)| node.raw);
        let left = count - picked.len();
        (picked, left)
    }

    /// 在完整的树里找，包括没有列出来的。
    pub fn find(&self, query: &str) -> String {
        Self::format_matches(query, &self.matches(query))
    }

    fn matches(&self, query: &str) -> Vec<&Node> {
        let (q, mut want) = (query.to_lowercase(), Relevance::new(query));
        let mut hits: Vec<(usize, &Node)> = self
            .nodes
            .iter()
            .filter(|n| n.shown && !n.secret)
            .filter_map(|n| {
                let hay = format!("{} {}", n.label, n.value).to_lowercase();
                let s = if hay.contains(&q) {
                    100
                } else {
                    want.count(&hay, usize::MAX) * 10
                };
                (s > 0 && (s >= 100 || s * 2 >= want.terms.len() * 10))
                    .then_some((s + usize::from(n.acts()), n))
            })
            .collect();
        hits.sort_by_key(|h| std::cmp::Reverse(h.0));
        hits.into_iter().take(12).map(|(_, n)| n).collect()
    }

    fn format_matches(query: &str, hits: &[&Node]) -> String {
        if hits.is_empty() {
            return format!("没有找到「{query}」");
        }
        hits.iter().map(|n| n.line()).collect::<Vec<_>>().join("\n")
    }

    fn node(&self, id: &str) -> Option<&Node> {
        let n: u32 = id.trim().trim_start_matches(['e', 'E', '#']).parse().ok()?;
        self.nodes.iter().find(|x| x.id == n)
    }

    /// 编号对应平台数组里的第几个。
    pub fn index(&self, id: &str) -> Option<usize> {
        self.node(id).map(|n| n.raw)
    }

    /// 目标的真实名字与角色。风险判断只认这里读到的名字，不认模型怎么称呼它。
    pub fn describe(&self, id: &str) -> Option<Bound> {
        self.node(id).map(|n| Bound {
            id: format!("e{}", n.id),
            raw: n.raw,
            role: n.role.clone(),
            label: clip(&n.label, 60),
            ident: clip(&n.ident, 40),
            enabled: n.enabled,
            secret: n.secret,
        })
    }

    pub fn look(&self, id: &str) -> Option<Look> {
        self.node(id).map(|n| Look {
            role: n.role.clone(),
            label: n.label.clone(),
            within: n.within.clone(),
        })
    }

    /// 按长相重新找回目标。不唯一就算没找到，绝不猜。
    pub fn locate(&self, look: &Look) -> Option<Bound> {
        let mut hits: Vec<&Node> = self
            .nodes
            .iter()
            .filter(|n| {
                n.shown && n.enabled && !n.secret && n.role == look.role && n.label == look.label
            })
            .collect();
        if !look.within.is_empty() || hits.len() > 1 {
            hits.retain(|n| n.within == look.within);
        }
        match hits.as_slice() {
            [one] => self.describe(&one.id.to_string()),
            _ => None,
        }
    }

    pub fn focus(&self) -> Option<Bound> {
        self.nodes
            .iter()
            .find(|n| n.focused)
            .and_then(|n| self.describe(&n.id.to_string()))
    }

    /// 换了一段新对话：编号照旧，但要从头说一遍。
    pub fn unsay(&mut self) {
        self.told.clear();
        self.publication.forget();
    }

    pub fn app(&self) -> &str {
        &self.app
    }

    pub fn window(&self) -> &str {
        &self.window
    }

    pub fn len(&self) -> usize {
        self.nodes.len()
    }

    pub fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Bound {
    pub id: String,
    pub raw: usize,
    pub role: String,
    pub label: String,
    /// 开发者起的内部名字。提示词在变的搜索框，靠它才认得出是搜索框。
    #[serde(skip)]
    pub ident: String,
    pub enabled: bool,
    /// 密码框。只能由用户自己填。
    pub secret: bool,
}
