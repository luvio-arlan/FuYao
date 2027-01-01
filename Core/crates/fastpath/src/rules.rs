use fuyaevidence::{GroupBy, QuoteLens, SortKey, TodoLens, name_matches};

use crate::names::{Listed, app_list, squash};
use crate::num::amount;
use crate::{Command, Context, Parse, sites};

const LEAD: [&str; 21] = [
    "扶摇",
    "嗯",
    "呃",
    "那个",
    "那就",
    "那",
    "然后",
    "接着",
    "请你",
    "请",
    "麻烦你",
    "麻烦",
    "帮我",
    "帮忙",
    "给我",
    "你来",
    "我想",
    "我要",
    "现在",
    "先",
    "还是",
];
const TAIL: [&str; 9] = [
    "一下子",
    "一下",
    "好吗",
    "谢谢",
    "可以吗",
    "行吗",
    "吧",
    "呗",
    "哈",
];
const FIXES: [&str; 11] = [
    "等等",
    "等一下",
    "等下",
    "不对",
    "哦不",
    "噢不",
    "说错了",
    "错了",
    "算了",
    "应该是",
    "我是说",
];

fn strip_any<'a>(mut s: &'a str, pats: &[&str]) -> &'a str {
    loop {
        s = s.trim_start_matches(|c: char| c.is_whitespace() || "，,。.!！、~".contains(c));
        match pats.iter().find_map(|p| s.strip_prefix(p)) {
            Some(r) => s = r,
            None => return s,
        }
    }
}

fn strip_tail(mut s: &str) -> &str {
    loop {
        s = s.trim_end_matches(|c: char| c.is_whitespace() || "，,。.!！~".contains(c));
        match TAIL
            .iter()
            .find_map(|p| s.strip_suffix(p))
            .filter(|r| !r.is_empty())
        {
            Some(r) => s = r,
            None => return s,
        }
    }
}

fn has(s: &str, keys: &[&str]) -> bool {
    keys.iter().any(|k| s.contains(k))
}

fn is_question(s: &str) -> bool {
    let t = s.trim_end_matches(['。', '.', ' ']);
    (t.ends_with(['？', '?', '吗', '呢', '么'])
        && !t.ends_with("好吗")
        && !t.ends_with("可以吗")
        && !t.ends_with("行吗"))
        || [
            "怎么",
            "如何",
            "为什么",
            "为啥",
            "什么",
            "谁",
            "哪",
            "是不是",
            "有没有",
            "能不能告诉",
        ]
        .iter()
        .any(|p| t.starts_with(p))
}

fn split(text: &str) -> Vec<&str> {
    text.split(['，', ',', '。', '；', ';', '！', '!', '\n'])
        .flat_map(|s| s.split("然后"))
        .flat_map(spoken_cuts)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect()
}

/// 听写常常没有标点。「不对」两侧本来就是停顿处。
fn spoken_cuts(s: &str) -> Vec<&str> {
    const NO: &str = "不对";
    let mut out = Vec::new();
    let mut rest = s;
    let mut from = 0;
    while let Some(i) = rest[from..].find(NO).map(|i| i + from) {
        let end = i + NO.len();
        // 「对不对」「不对称」「不对劲」「不对外」不是改口。
        if rest[..i].ends_with('对') || rest[end..].starts_with(['称', '劲', '外', '等', '应'])
        {
            from = end;
            continue;
        }
        out.extend([&rest[..i], NO]);
        rest = &rest[end..];
        from = 0;
    }
    out.push(rest);
    out
}

/// 一句话里逐步成形的状态。
struct Reader<'a> {
    ctx: &'a Context,
    /// (id, name, settled, 是否本句新增)
    apps: Vec<(String, String, bool, bool)>,
    removed: Vec<(String, String)>,
    quote: Option<QuoteLens>,
    todo: Option<TodoLens>,
    quote_changed: bool,
    todo_changed: bool,
    out: Vec<Command>,
    unresolved: Vec<String>,
    /// 上一小句是单独的「不对」「等等」，下一小句按改口理解。
    pending_fix: bool,
    /// 上一小句刚去掉一个应用，紧接着的「换成乙」补的是它，不再多去一个。
    just_dropped: bool,
}

pub fn parse(text: &str, ctx: &Context) -> Parse {
    let text = text.trim();
    if text.is_empty() {
        return Parse::default();
    }
    let bare = strip_tail(strip_any(text, &LEAD));
    if [
        "停",
        "停下",
        "停止",
        "停一停",
        "叫停",
        "取消",
        "别弄了",
        "别动",
        "不用了",
        "算了",
        "stop",
    ]
    .contains(&squash(bare).as_str())
    {
        return Parse {
            commands: vec![Command::Stop],
            unresolved: vec![],
        };
    }
    if let Some(commands) =
        crate::office::read(text, ctx).or_else(|| crate::control::read(strip_any(text, &LEAD), ctx))
    {
        return Parse {
            commands,
            unresolved: vec![],
        };
    }
    if is_question(text) {
        return Parse {
            commands: vec![],
            unresolved: vec![text.to_owned()],
        };
    }
    let mut r = Reader {
        ctx,
        apps: ctx
            .chosen
            .iter()
            .map(|id| {
                let name = ctx
                    .apps
                    .iter()
                    .find(|a| &a.id == id)
                    .and_then(|a| a.names.first());
                (id.clone(), name.cloned().unwrap_or_default(), true, false)
            })
            .collect(),
        removed: vec![],
        quote: ctx.quote_lens.clone(),
        todo: ctx.todo_lens.clone(),
        quote_changed: false,
        todo_changed: false,
        out: vec![],
        unresolved: vec![],
        pending_fix: false,
        just_dropped: false,
    };
    let clauses = split(text);
    let n = clauses.len();
    for (i, c) in clauses.into_iter().enumerate() {
        r.clause(c, i + 1 < n);
    }
    r.finish()
}

fn unquote(s: &str) -> &str {
    s.trim()
        .trim_matches(['「', '」', '“', '”', '"', '\'', '《', '》'])
}

impl Reader<'_> {
    fn finish(self) -> Parse {
        let mut commands = Vec::new();
        for (app_id, name) in self.removed {
            if self.ctx.chosen.contains(&app_id) && !self.apps.iter().any(|a| a.0 == app_id) {
                commands.push(Command::RemoveApp { app_id, name });
            }
        }
        for (app_id, name, settled, fresh) in self.apps {
            if fresh {
                commands.push(Command::OpenApp {
                    app_id,
                    name,
                    settled,
                });
            }
        }
        commands.extend(self.out);
        if let (true, Some(lens)) = (self.quote_changed, self.quote) {
            commands.push(Command::QuoteLens { lens });
        }
        if let (true, Some(lens)) = (self.todo_changed, self.todo) {
            commands.push(Command::TodoLens { lens });
        }
        Parse {
            commands,
            unresolved: self.unresolved,
        }
    }

    fn add(&mut self, l: Listed, more: bool) {
        for (h, settled) in l.hits {
            if !self.apps.iter().any(|a| a.0 == h.id) {
                // 改口前就选中的，重说一遍不算新开。
                let kept = self.ctx.chosen.contains(&h.id);
                self.apps.push((h.id, h.name, settled || more, !kept));
            }
        }
        self.unresolved.extend(l.unresolved);
    }

    fn drop_app(&mut self, id: &str) {
        if let Some(i) = self.apps.iter().position(|a| a.0 == id) {
            let a = self.apps.remove(i);
            self.removed.push((a.0, a.1));
        }
    }

    /// 整段恰好是应用名列表时才算数。
    fn pure_apps(&self, s: &str) -> Option<Listed> {
        let l = app_list(strip_tail(s), self.ctx);
        (l.unresolved.is_empty() && !l.hits.is_empty()).then_some(l)
    }

    fn clause(&mut self, raw: &str, more: bool) {
        let mut s = strip_any(raw, &LEAD);
        let fixed = strip_any(s, &FIXES);
        let correcting = fixed.len() != s.len() || self.pending_fix;
        s = strip_tail(strip_any(fixed, &LEAD));
        self.pending_fix = s.is_empty() && correcting;
        if s.is_empty() || TAIL.contains(&s) {
            return;
        }
        // 「不对，打开甲和乙」是整句重说，前面点的应用都不算。
        if correcting && ["打开", "启动"].iter().any(|p| s.starts_with(p)) {
            for id in self.apps.iter().map(|a| a.0.clone()).collect::<Vec<_>>() {
                self.drop_app(&id);
            }
        }
        let dropped = std::mem::take(&mut self.just_dropped);
        let ok = self.app_edit(s, correcting, dropped, more)
            || self.quit(s)
            || self.evidence(s)
            || self.open(s, more)
            || self.navigate(s);
        if !ok {
            self.unresolved.push(s.to_owned());
        }
    }

    fn app_edit(&mut self, s: &str, correcting: bool, dropped: bool, more: bool) -> bool {
        if self.apps.is_empty() {
            return false;
        }
        for sep in ["换成", "改成", "改为", "换为"] {
            if let Some((a, b)) = s.split_once(sep) {
                let a = ["把", "不要打开", "别打开", "不要", "去掉", "不开"]
                    .iter()
                    .find_map(|p| a.strip_prefix(p))
                    .unwrap_or(a);
                let new = self.pure_apps(b);
                let old = if a.is_empty() {
                    None
                } else {
                    self.pure_apps(a)
                };
                let (Some(new), true) = (new, a.is_empty() || old.is_some()) else {
                    return false;
                };
                match old {
                    Some(o) => o.hits.iter().for_each(|(h, _)| self.drop_app(&h.id)),
                    None if dropped => {}
                    None => {
                        if let Some(last) = self.apps.last().map(|a| a.0.clone()) {
                            self.drop_app(&last);
                        }
                    }
                }
                self.add(new, more);
                return true;
            }
        }
        if let Some(l) = [
            "不要打开",
            "别打开",
            "不用打开",
            "不是",
            "不要",
            "去掉",
            "不开",
        ]
        .iter()
        .find_map(|p| s.strip_prefix(p))
        .and_then(|r| self.pure_apps(r))
        {
            l.hits.iter().for_each(|(h, _)| self.drop_app(&h.id));
            self.just_dropped = true;
            return true;
        }
        if let Some(l) = ["还有", "加上", "再加", "再开", "也打开", "是", "要"]
            .iter()
            .find_map(|p| s.strip_prefix(p))
            .and_then(|r| self.pure_apps(r))
        {
            self.add(l, more);
            return true;
        }
        if correcting && let Some(l) = self.pure_apps(s) {
            if let Some(last) = self.apps.last().map(|a| a.0.clone()) {
                self.drop_app(&last);
            }
            self.add(l, more);
            return true;
        }
        false
    }

    /// 「退出微信」「把日历和备忘录关掉」「退出这个应用」。名字必须整段对得上：
    /// 「退出登录」「关闭微信通知」都不是退出应用。
    fn quit(&mut self, s: &str) -> bool {
        const ENDS: [&str; 7] = ["都退出", "都关掉", "退出", "退掉", "关掉", "关闭", "关了"];
        let obj = if let Some(r) = s.strip_prefix('把') {
            ENDS.iter().find_map(|p| r.strip_suffix(p))
        } else {
            ["退出", "退掉", "关掉", "关闭", "关了", "quit "]
                .iter()
                .find_map(|p| s.strip_prefix(p))
        };
        let Some(obj) = obj.map(str::trim).filter(|o| !o.is_empty()) else {
            return false;
        };
        let front = [
            "这个应用",
            "当前应用",
            "这个软件",
            "当前软件",
            "这个app",
            "这个程序",
        ];
        if front.contains(&squash(obj).as_str()) {
            self.out.push(Command::QuitApp {
                app_id: String::new(),
                name: String::new(),
            });
            return true;
        }
        let Some(l) = self.pure_apps(obj) else {
            return false;
        };
        for (h, _) in l.hits {
            // 同一句里先开后关，或者之前选过的，都不再算「要打开的」。
            self.apps.retain(|a| a.0 != h.id);
            self.out.push(Command::QuitApp {
                app_id: h.id,
                name: h.name,
            });
        }
        true
    }

    fn open(&mut self, s: &str, more: bool) -> bool {
        let Some(obj) = ["打开", "启动", "切换到", "切到", "运行", "open "]
            .iter()
            .find_map(|p| s.strip_prefix(p))
        else {
            return false;
        };
        for sep in ["搜索", "搜"] {
            if let Some((a, q)) = obj.split_once(sep)
                && let Some(l) = self.pure_apps(a.trim_end_matches(['并', '来']))
                && let ([(h, _)], false) = (l.hits.as_slice(), q.trim().is_empty())
            {
                self.out.push(Command::Search {
                    query: unquote(q).to_owned(),
                    app_id: Some(h.id.clone()),
                });
                return true;
            }
            if let Some((a, q)) = obj.split_once(sep)
                && let Some(url) = sites::search(
                    a.trim_end_matches(['并', '来']),
                    unquote(q.strip_prefix("一下").unwrap_or(q)),
                )
            {
                self.out.push(Command::OpenUrl { url });
                return true;
            }
        }
        if let Some(u) = web_address(obj.trim()) {
            self.out.push(Command::OpenUrl { url: u });
            return true;
        }
        if menu(s).is_some() {
            return false;
        }
        let l = app_list(obj, self.ctx);
        if l.hits.is_empty() {
            // 没装这个应用，但它是个大家都认得的网站。
            if let Some(url) = sites::home(obj) {
                self.out.push(Command::OpenUrl { url });
                return true;
            }
            return false;
        }
        self.add(l, more);
        true
    }

    fn navigate(&mut self, s: &str) -> bool {
        if ["撤销", "撤回", "撤销刚才的操作", "退回去", "还原"].contains(&s) {
            self.out.push(Command::Undo);
            return true;
        }
        if let Some(c) = menu(s) {
            self.out.push(Command::Menu { command: c.into() });
            return true;
        }
        if let Some((d, a)) = scroll(s) {
            self.out.push(Command::Scroll {
                direction: d.into(),
                amount: a.into(),
            });
            return true;
        }
        if let Some(rest) = ["点击", "点一下", "单击", "按一下"]
            .iter()
            .find_map(|p| s.strip_prefix(p))
        {
            let l = unquote(rest);
            let l = l.strip_suffix("按钮").unwrap_or(l).trim();
            if !l.is_empty() && l.chars().count() <= 24 {
                self.out.push(Command::Click {
                    label: unquote(l).to_owned(),
                });
                return true;
            }
            return false;
        }
        for verb in ["搜索", "搜"] {
            let Some((a, q)) = s.split_once(verb) else {
                continue;
            };
            let q = unquote(q.strip_prefix("一下").unwrap_or(q));
            if q.is_empty() {
                return false;
            }
            if a.is_empty() {
                self.out.push(Command::Search {
                    query: q.to_owned(),
                    app_id: None,
                });
                return true;
            }
            let place = ["在", "用", "去"].iter().find_map(|p| a.strip_prefix(p));
            let place = place.map(|p| {
                ["里面", "里", "上", "中"]
                    .iter()
                    .find_map(|x| p.strip_suffix(x))
                    .unwrap_or(p)
            });
            if let Some(l) = place.and_then(|p| self.pure_apps(p))
                && let [(h, _)] = l.hits.as_slice()
            {
                self.out.push(Command::Search {
                    query: q.to_owned(),
                    app_id: Some(h.id.clone()),
                });
                return true;
            }
            // 「在B站搜……」「B站搜……」：直接到结果页。
            if let Some(url) = sites::search(place.unwrap_or(a), q) {
                self.out.push(Command::OpenUrl { url });
                return true;
            }
            return false;
        }
        false
    }

    // ───────────── 资料与表格 ─────────────

    fn evidence(&mut self, s: &str) -> bool {
        // 带外发意味的句子不归快路。
        if has(
            s,
            &[
                "发给", "发送", "发到", "邮件", "打印", "上传", "分享", "转给", "寄",
            ],
        ) {
            return false;
        }
        if has(s, &["删除", "删掉", "废纸篓", "扔掉", "删了"]) {
            // Destructive requests are accepted only as a whole utterance
            // by control::read. A fragment never owns the attachment list.
            return false;
        }
        let mut hit = false;
        if s.contains("报价") && has(s, &["表", "排", "比", "核对", "汇总", "整理"]) {
            if self.quote.is_none() {
                self.out.push(Command::Quotes);
                self.quote = Some(QuoteLens::default());
            }
            hit = true;
        }
        if has(s, &["待办", "代办", "行动项"])
            && has(s, &["合", "整理", "汇总", "列", "提取", "找", "收", "抽"])
        {
            if self.todo.is_none() {
                self.out.push(Command::Todos);
                self.todo = Some(TodoLens::default());
            }
            hit = true;
        }
        self.quote_lens(s) || self.todo_lens(s) || hit
    }

    fn quote_lens(&mut self, s: &str) -> bool {
        let Some(mut lens) = self.quote.clone() else {
            return false;
        };
        if self.fact(s) {
            return true;
        }
        // 缺失项本来就会标出，这半句不需要改变口径；前面若还说了怎么排，照样听。
        let mut s = s;
        if has(s, &["没写", "缺", "未写", "没有写", "不明确"]) && has(s, &["标", "圈", "提醒"])
        {
            let cut = ["没写", "缺", "未写", "没有写", "不明确"]
                .iter()
                .filter_map(|w| s.find(w))
                .min()
                .unwrap_or(0);
            let head = &s[..cut];
            let head = head.trim_end_matches("把").trim_end();
            s = head.strip_suffix("运费").unwrap_or(head).trim_end();
            if s.is_empty() || !has(s, &["按", "排", "比"]) {
                return true;
            }
        }
        if ["看全部", "全部都看", "恢复全部", "都显示"].contains(&s) {
            lens.only_items.clear();
            lens.exclude.clear();
        } else if let Some(r) = ["只看", "只比", "只算"]
            .iter()
            .find_map(|p| s.strip_prefix(p))
        {
            let r = squash(r.trim_end_matches('的'));
            let picked: Vec<String> = self
                .ctx
                .items
                .iter()
                .filter(|i| r.chars().count() >= 2 && squash(i).contains(&r))
                .cloned()
                .collect();
            if picked.is_empty() {
                return false;
            }
            lens.only_items = picked;
        } else if let Some(r) = ["去掉", "不要", "排除", "不看", "不算"]
            .iter()
            .find_map(|p| s.strip_prefix(p))
        {
            let hits = self
                .ctx
                .suppliers
                .iter()
                .filter(|x| name_matches(x, r))
                .count();
            if hits != 1 {
                return false;
            }
            lens.exclude.push(r.trim().to_owned());
        } else {
            let intent = has(s, &["按", "比", "排", "看"]);
            let key = if s.contains("到手") {
                SortKey::Landed
            } else if s.contains("单价") {
                SortKey::UnitPrice
            } else if has(s, &["货款", "总价", "小计"]) {
                SortKey::Goods
            } else if s.contains("运费") {
                SortKey::Shipping
            } else {
                let desc = has(s, &["从高到低", "从大到小", "降序", "倒序", "倒过来"]);
                let asc = has(s, &["从低到高", "从小到大", "升序"]);
                if desc == asc {
                    return false;
                }
                lens.descending = desc;
                self.quote = Some(lens);
                self.quote_changed = true;
                return true;
            };
            if !intent {
                return false;
            }
            lens.sort = key;
            lens.descending = has(s, &["从高到低", "从大到小", "降序", "倒序"]);
        }
        self.quote = Some(lens);
        self.quote_changed = true;
        true
    }

    /// 「青禾运费 20」「青禾包邮」。
    fn fact(&mut self, s: &str) -> bool {
        let (who, value) = if let Some((a, b)) = s.split_once("运费") {
            if a.ends_with('免') {
                (a.trim_end_matches('免'), Some("0".to_owned()))
            } else {
                (a, amount(b))
            }
        } else if let Some(a) = s.strip_suffix("包邮") {
            (a, Some("0".to_owned()))
        } else {
            return false;
        };
        let Some(value) = value else { return false };
        let who = who.trim().trim_end_matches(['的', '是', '家']).trim();
        let subject = if who.is_empty() {
            match self.ctx.missing_shipping.as_slice() {
                [one] => one.clone(),
                _ => return false,
            }
        } else {
            let mut m = self.ctx.suppliers.iter().filter(|x| name_matches(x, who));
            match (m.next(), m.next()) {
                (Some(x), None) => x.clone(),
                _ => return false,
            }
        };
        self.out.push(Command::Fact { subject, value });
        true
    }

    fn todo_lens(&mut self, s: &str) -> bool {
        let Some(mut lens) = self.todo.clone() else {
            return false;
        };
        if ["看全部", "全部都看", "恢复全部", "都显示"].contains(&s) {
            lens.only_owners.clear();
        } else if let Some(r) = ["只看", "只要", "只留"]
            .iter()
            .find_map(|p| s.strip_prefix(p))
        {
            let r = r.trim_end_matches("的待办").trim_end_matches('的');
            let parts: Vec<&str> = r.split(['和', '、', '跟']).map(str::trim).collect();
            if !parts.iter().all(|p| self.ctx.owners.iter().any(|o| o == p)) {
                return false;
            }
            lens.only_owners = parts.into_iter().map(str::to_owned).collect();
        } else if !s.contains('按') {
            return false;
        } else if has(s, &["负责人", "按人"]) {
            lens.group = GroupBy::Owner;
        } else if has(s, &["截止", "到期", "期限"]) {
            lens.group = GroupBy::Due;
        } else if has(s, &["会议", "日期"]) {
            lens.group = GroupBy::Meeting;
        } else {
            return false;
        }
        self.todo = Some(lens);
        self.todo_changed = true;
        true
    }
}

fn web_address(s: &str) -> Option<String> {
    // Only the authority is case insensitive. Do not rewrite the resource
    // that the user named or its query, percent escapes and fragment.
    let body = match s.split_once("://") {
        Some((scheme, body))
            if scheme.eq_ignore_ascii_case("https") || scheme.eq_ignore_ascii_case("http") =>
        {
            body
        }
        Some(_) => return None,
        None => s,
    };
    let host = body.split(['/', '?', '#']).next()?.to_ascii_lowercase();
    let tail = body.get(host.len()..)?;
    let tld = host.rsplit_once('.')?.1;
    let known = [
        "com", "cn", "org", "net", "io", "ai", "dev", "app", "edu", "gov", "co", "me",
    ]
    .contains(&tld);
    let clean = body.chars().all(|c| c.is_ascii_graphic())
        && host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-');
    (known && clean).then(|| format!("https://{host}{tail}"))
}

/// 说的是窗口本身的大小和位置。「缩小窗口」是变小一圈，收进程序坞要说「最小化」。
fn window(s: &str) -> Option<&'static str> {
    let k = s
        .replace("当前", "")
        .replace("这个", "")
        .replace("应用的窗口", "窗口")
        .replace("整个", "")
        .replace("一下", "")
        .replace("给我", "")
        .replace("再", "")
        .replace("稍微", "");
    let k = k.trim_start_matches(['把', '将', '让']);
    // 两种语序都认：「缩小窗口」「窗口缩小一点」。
    let how = if let Some(rest) = k.strip_prefix("窗口") {
        rest
    } else {
        k.trim_end_matches("一点").strip_suffix("窗口")?
    };
    let how = how
        .trim_start_matches(['变', '调', '弄', '改', '缩', '放', '拉'])
        .trim_start_matches(['得', '到', '在', '成', '往'])
        .trim_end_matches("一点")
        .trim_end_matches("一些")
        .trim_end_matches(['点', '些', '边', '侧']);
    Some(match how {
        "小" => "window_smaller",
        "大" => "window_larger",
        "一半" | "小一半" | "小到一半" => "window_half",
        "最大化" | "最大" | "铺满" | "铺满屏幕" | "占满屏幕" => "window_fill",
        "左" | "左半屏" | "靠左" | "屏幕左" | "左半" => "window_left",
        "右" | "右半屏" | "靠右" | "屏幕右" | "右半" => "window_right",
        "居中" | "中间" | "屏幕中间" | "正中间" | "屏幕中央" => "window_center",
        _ => return None,
    })
}

fn menu(s: &str) -> Option<&'static str> {
    if let Some(c) = window(s) {
        return Some(c);
    }
    let k = s
        .replace("当前", "")
        .replace("这个", "")
        .replace("页面", "页");
    let k = k
        .replace("标签页", "标签")
        .replace("关掉", "关闭")
        .replace("把标签关闭", "关闭标签")
        .replace("把窗口关闭", "关闭窗口");
    Some(match k.as_str() {
        "关闭标签" => "close_tab",
        "关闭窗口" => "close_window",
        "新建标签" | "打开新标签" | "新开一个标签" | "开个新标签" => "new_tab",
        "下一个标签" | "切到下一个标签" | "切换到下一个标签" => "next_tab",
        "上一个标签" | "切到上一个标签" | "切换到上一个标签" => "prev_tab",
        "返回" | "后退" | "返回上一页" | "回到上一页" => "back",
        "前进" => "forward",
        "刷新" | "刷新页" | "重新加载" => "reload",
        "放大" | "放大一点" => "zoom_in",
        "缩小" | "缩小一点" => "zoom_out",
        "实际大小" | "恢复原始大小" | "恢复缩放" => "zoom_reset",
        "最小化" | "最小化窗口" => "minimize",
        "一键三连"
        | "三连"
        | "点个三连"
        | "来个三连"
        | "给他一键三连"
        | "给她一键三连"
        | "给它一键三连"
        | "给这个视频一键三连"
        | "给视频一键三连" => "triple",
        _ => return None,
    })
}

fn scroll(s: &str) -> Option<(&'static str, &'static str)> {
    if [
        "滚到底部",
        "滚到最下面",
        "翻到最下面",
        "到底部",
        "翻到底",
        "滚到底",
    ]
    .contains(&s)
    {
        return Some(("down", "end"));
    }
    if [
        "滚到顶部",
        "滚到最上面",
        "翻到最上面",
        "到顶部",
        "回到顶部",
        "滚到顶",
    ]
    .contains(&s)
    {
        return Some(("up", "end"));
    }
    let t = s.trim_start_matches(['向', '往']);
    let (dir, rest) = t
        .strip_prefix('下')
        .map(|r| ("down", r))
        .or_else(|| t.strip_prefix('上').map(|r| ("up", r)))?;
    let rest = ["滚动", "滚", "滑动", "滑", "翻"]
        .iter()
        .find_map(|v| rest.strip_prefix(v))?;
    match rest {
        "" | "一屏" | "一页" | "页" => Some((dir, "page")),
        "一点" | "一点点" | "一些" => Some((dir, "little")),
        _ => None,
    }
}
