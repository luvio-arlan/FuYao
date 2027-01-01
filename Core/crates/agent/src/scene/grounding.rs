//! A provider suggests an ID. Only the observed hierarchy and original
//! user utterance can resolve an ambiguous target or supply a missing fact.
//! A clarification is a terminal *non-action* and contains no proposed value.

mod literal;
use super::{Bound, Node, Scene, clip, humanize};
use serde_json::{Value, json};

/// Phrase boundaries prevent matching ID 37 inside 0037, or John in Johnson.
/// Han text runs words together, so use character matching for those words.
fn word(c: char) -> bool {
    c == '_'
        || (c.is_alphanumeric()
            && !matches!(c, '\u{3400}'..='\u{9fff}' | '\u{20000}'..='\u{323af}'))
}

pub(super) fn mentions(text: &str, name: &str) -> bool {
    if name.is_empty() {
        return false;
    }
    let left = name.chars().next().is_some_and(word);
    let right = name.chars().next_back().is_some_and(word);
    text.match_indices(name).any(|(i, _)| {
        (!left || !text[..i].chars().next_back().is_some_and(word))
            && (!right || !text[i + name.len()..].chars().next().is_some_and(word))
    })
}

fn negative(clause: &str) -> bool {
    [
        "不要",
        "别",
        "不用",
        "不许",
        "不动",
        "不点",
        "不填",
        "不提交",
        "不发送",
        "不改",
        "不删",
        "保留",
        "除外",
        "not",
        "never",
        "don't",
        "don’t",
        "without",
        "except",
        "skip",
        "avoid",
        "leave",
        "ignore",
    ]
    .iter()
    .any(|word| mentions(clause, word))
}

fn positive_row(text: &str, context: &str) -> bool {
    let context = context.trim().to_lowercase();
    if context.is_empty() || context.ends_with('…') {
        return false;
    }
    let mut present = false;
    for clause in text.split(['.', '。', '，', ',', ';', '；', '!', '！', '?', '？', '\n']) {
        if mentions(clause, &context) {
            if negative(clause) {
                return false;
            }
            present = true;
        }
    }
    present
}

/// Strong, factual field names only. Titles, search boxes, messages and
/// other free composition fields must remain usable for creative writing.
const FACTS: &[&[&str]] = &[
    &[
        "工号",
        "员工号",
        "员工编号",
        "职工号",
        "employee id",
        "employee number",
        "staff id",
        "staff number",
    ],
    &[
        "学号",
        "学生编号",
        "student id",
        "student number",
        "student no",
    ],
    &[
        "姓名",
        "全名",
        "真实名字",
        "full name",
        "legal name",
        "your name",
    ],
    &["姓氏", "last name", "family name", "surname"],
    &["名叫", "first name", "given name"],
    &["部门", "科室", "院系", "department", "dept", "division"],
    &[
        "单位名称",
        "公司",
        "组织名称",
        "机构名称",
        "company",
        "organization",
        "organisation",
        "employer",
    ],
    &["邮箱", "邮件地址", "电邮", "email", "e-mail"],
    &[
        "电话",
        "手机",
        "座机",
        "phone",
        "mobile",
        "tel",
        "telephone",
    ],
    &[
        "邮编",
        "邮政编码",
        "postal code",
        "postcode",
        "zip code",
        "zipcode",
    ],
    &[
        "现居",
        "所在城市",
        "城市",
        "current city",
        "city",
        "city of residence",
    ],
    &[
        "故乡",
        "家乡",
        "籍贯",
        "出生地",
        "home town",
        "hometown",
        "birthplace",
        "city of birth",
    ],
    &[
        "联系地址",
        "通讯地址",
        "收件地址",
        "住址",
        "详细地址",
        "street",
        "mailing address",
        "home address",
        "postal address",
    ],
    &[
        "生日",
        "出生日期",
        "出生年月",
        "date of birth",
        "dob",
        "birthday",
        "birth date",
    ],
    &["学校", "校名", "school", "university"],
    &[
        "证件号",
        "身份证号",
        "身份证件",
        "id number",
        "national id",
        "passport number",
        "护照号",
    ],
    &["省份", "province", "州名"],
    &["国家", "country", "国籍", "nationality"],
    &["账号", "用户名", "username", "user name", "login id"],
    &["专业", "major", "field of study"],
];

fn facts(s: &str) -> u32 {
    FACTS.iter().enumerate().fold(0, |bits, (i, keys)| {
        if keys.iter().any(|k| mentions(s, k)) {
            bits | (1u32 << i)
        } else {
            bits
        }
    })
}

fn field_kind(n: &Node) -> u32 {
    let label = n
        .label
        .trim_matches(|c: char| c.is_whitespace() || "*:：".contains(c))
        .to_lowercase();
    match label.as_str() {
        "name" | "名字" => facts("full name"),
        "zip" => facts("postal code"),
        "address" | "地址" => facts("street"),
        "id" | "编号" => facts("id number"),
        _ => {
            let kind = facts(&label);
            if kind != 0 || !label.is_empty() {
                kind
            } else {
                facts(&humanize(&n.ident))
            }
        }
    }
}

/// Ignore an explicit submit/send limitation only while checking a field.
/// "Don't change City without submitting" still excludes the City field.
fn excluded(part: &str, label: &str, typing: bool) -> bool {
    let part = if typing {
        fuyacontrol::draft::before_limit(part).unwrap_or(part)
    } else {
        part
    };
    if !mentions(part, label) {
        return false;
    }
    let rest = part.replace(label, " ");
    negative(&rest)
        || ["不", "勿", "禁止"]
            .iter()
            .any(|p| part.contains(&format!("{p}{label}")))
}

fn assigns_field(goal: &str) -> bool {
    [
        "填",
        "一栏",
        "输入框",
        "写入",
        "改为",
        "改成",
        "填到",
        "栏位",
        "栏里",
        " field",
        " box",
        "fill in ",
        "put ",
        "enter ",
        "set my ",
        "add ",
    ]
    .iter()
    .any(|p| goal.contains(p))
}

fn check_field(
    node: &Node,
    raw_goal: &str,
    goal: &str,
    text: &str,
    form_only: bool,
) -> Option<&'static str> {
    if !node.edit {
        return Some("field");
    }
    let label = label_key(&node.label);
    let kind = field_kind(node);
    let intent = facts(goal);
    if kind != 0 && intent != 0 && kind & intent == 0 {
        return Some("field");
    }
    let named = mentions(goal, &label);
    // A concrete value paired with an explicit destination may not drift to
    // a differently named field, including a free-text fallback. Leave
    // composition and search available when no such assignment was made.
    let assignment = assigns_field(goal)
        && !text.is_empty()
        && raw_goal.contains(text)
        && (intent != 0
            || goal.contains(" field")
            || goal.contains(" box")
            || goal.contains('栏')
            || goal.contains("输入框"));
    if !form_only
        && !assignment
        && (kind == 0 || matches!(node.role.as_str(), "AXSearchField" | "AXTextArea"))
    {
        return None;
    }
    if (form_only || assignment) && !named && kind & intent == 0 {
        return Some("field");
    }
    let must_pair = intent.count_ones() > 1 || ((form_only || assignment) && kind == 0);
    if !literal::supplied(raw_goal, text, &label, kind, must_pair) {
        return Some("value");
    }
    None
}

fn label_key(label: &str) -> String {
    label
        .trim_matches(|c: char| c.is_whitespace() || ":：*….".contains(c))
        .to_lowercase()
}

impl Scene {
    pub(crate) fn clarify(
        &self,
        action: &str,
        target: &Bound,
        goal: &str,
        text: &str,
        form_only: bool,
    ) -> Option<Value> {
        let n = self.node(&target.id)?;
        let question = |reason: &str, candidates: &[&Node]| {
            let choices: Vec<_> = candidates
                .iter()
                .take(100)
                .map(|node| {
                    json!({
                        "raw": node.raw, "context": node.within, "label": clip(&node.label,60)
                    })
                })
                .collect();
            json!({"verb": "clarify", "action": action, "reason": reason, "choices": choices, "proposalRaw": n.raw})
        };
        if !n.shown || n.secret || !n.enabled {
            return Some(question("unavailable", &[]));
        }
        let raw_goal = goal;
        let goal = goal.to_lowercase();
        let label = label_key(&n.label);
        let limits = fuyacontrol::draft::limits(raw_goal);
        if action == "type" && limits.read_only {
            return Some(question("excluded", &[]));
        }
        if action == "click"
            && limits.no_submit
            && (!fuyacontrol::draft::requested(&goal)
                || !fuyacontrol::draft::label(&fuyacontrol::key(&label)))
        {
            return Some(question("unavailable", &[]));
        }
        if action == "click"
            && !n.edit
            && fuyacontrol::draft::requested(&goal)
            && !fuyacontrol::draft::label(&fuyacontrol::key(&label))
            && (label == "post"
                || fuyacontrol::draft::RIVALS
                    .iter()
                    .any(|w| mentions(&label, w)))
        {
            return Some(question("unavailable", &[]));
        }
        let matches: Vec<_> = self
            .nodes
            .iter()
            .filter(|other| {
                !other.secret
                    && other.shown
                    && other.enabled
                    && n.role == other.role
                    && (action != "type" || other.edit)
                    && label_key(&other.label) == label
            })
            .collect();
        if matches.len() > 1 {
            let mut named = matches
                .iter()
                .filter(|other| positive_row(&goal, &other.within));
            if named.next().is_none_or(|other| other.id != n.id) || named.next().is_some() {
                return Some(question("target", &matches));
            }
        }
        if form_only && (self.partial || !n.edit || n.label.is_empty()) {
            return Some(question("field", &[]));
        }
        if action != "point"
            && !label.is_empty()
            && literal::clauses(&goal).any(|part| excluded(part, &label, action == "type"))
        {
            return Some(question("excluded", &[]));
        }
        if action == "type"
            && let Some(reason) = check_field(n, raw_goal, &goal, text, form_only)
        {
            let selected = [n];
            return Some(question(
                reason,
                if reason == "value" { &selected } else { &[] },
            ));
        }
        None
    }
}
