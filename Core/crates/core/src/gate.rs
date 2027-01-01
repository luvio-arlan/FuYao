//! 统一动作闸门：风险分类与投递前校验的全部判定。

use fuyaprotocol::{ActionIntent, RiskClass};

/// 点目标投递新鲜度窗口（毫秒）。初始值，待真机校准。
pub const DEFAULT_FRESHNESS_MS: u64 = 250;

pub fn default_freshness_ms() -> u64 {
    DEFAULT_FRESHNESS_MS
}

/// 按动词与目标资源判定风险类别。模型给出的 `risk_hint` 不参与判定。
///
/// 未知动词归为最严格类并会被闸门拒绝（`unsupported_capability`）。
/// 点按、按键与菜单只是手段，后果写在目标标签上：点「发送」就是发送，点「删除」就是删除。
pub fn classify(intent: &ActionIntent) -> RiskClass {
    let by_verb = classify_verb(&intent.verb);
    let param = |k: &str| intent.params.get(k).map_or("", String::as_str);
    // 视觉定位和会耗费资产的应用手势都必须独立确认。
    if intent.verb == "press_key" && param("gesture") == "triple" {
        return RiskClass::Irreversible;
    }
    match intent.verb.as_str() {
        "press_key" => {
            let app = intent.target.as_ref().and_then(|t| t.app_id.as_deref());
            return by_verb.max(classify_key(
                param("key"),
                param("into"),
                app.unwrap_or_default(),
            ));
        }
        // 网址也能把数据带出去：用户没提过的地方，又带着长参数，先问。
        "launch_url" => {
            let url = param("url");
            let query = url.split_once('?').map_or(0, |(_, q)| q.len());
            let carries = param("origin") == "model" && (query > 80 || url.len() > 240);
            return if carries {
                RiskClass::Irreversible
            } else {
                by_verb
            };
        }
        // 右键只是打开菜单，后果在菜单里的那一项上。
        "click" if param("button") == "right" => return by_verb,
        "click" | "invoke_menu" => {}
        _ => return by_verb,
    }
    let dragged = intent.params.contains_key("onto_name") || intent.params.contains_key("to_x");
    let label = intent
        .target
        .iter()
        .flat_map(|t| [t.label.as_deref(), t.r#ref.as_deref()])
        .flatten()
        .chain(intent.params.values().map(String::as_str))
        .map(str::to_lowercase)
        .collect::<Vec<_>>()
        .join("\n");
    let chat = intent
        .target
        .as_ref()
        .and_then(|t| t.app_id.as_deref())
        .is_some_and(talks);
    if mentions(&label, &DESTRUCTIVE) {
        RiskClass::Destructive
    } else if mentions(&label, &OUTWARD)
        || param("grounding") == "blind" && (param("note").trim().is_empty() || chat)
        // 在聊天应用里松手，可能就把文件发出去了。
        || dragged && chat
    {
        // 听错、同音字、编号、部分匹配都可能改变目标。用实际的标签判断，来源不豁免。
        RiskClass::Irreversible
    } else if dragged {
        by_verb.max(RiskClass::Reversible)
    } else {
        by_verb
    }
}

const DESTRUCTIVE: [&str; 21] = [
    "删除",
    "移除",
    "清空",
    "抹掉",
    "废纸篓",
    "不存储",
    "不保存",
    "放弃",
    "注销",
    "卸载",
    "退出登录",
    "delete",
    "remove",
    "erase",
    "trash",
    "discard",
    "don't save",
    "empty",
    "uninstall",
    "reset",
    "sign out",
];

const OUTWARD: [&str; 45] = [
    "发送",
    "提交",
    "发布",
    "发表",
    "支付",
    "付款",
    "购买",
    "下单",
    "转账",
    "分享",
    "上传",
    "回复",
    "同意",
    "授权",
    "订阅",
    "转发",
    "邀请",
    "send",
    "submit",
    "post",
    "publish",
    "pay",
    "buy",
    "purchase",
    "order",
    "share",
    "upload",
    "reply",
    "agree",
    "authorize",
    "subscribe",
    "forward",
    "invite",
    "tweet",
    "确认下单",
    "批准",
    "允许",
    "投币",
    "approve",
    "allow",
    "donate",
    "checkout",
    "transfer",
    "confirm",
    "accept",
];

/// 和人说话的应用。里面一个说不出名字的图标，可能就是发送。
fn talks(app: &str) -> bool {
    let app = app.to_lowercase();
    [
        "xinwechat",
        "wework",
        "com.tencent.qq",
        "mail",
        "mobilesms",
        "messages",
        "telegram",
        "whatsapp",
        "dingtalk",
        "lark",
        "feishu",
        "slack",
        "discord",
        "teams",
        "skype",
        "signal",
        "naver.line",
    ]
    .iter()
    .any(|w| app.contains(w))
        && app != "com.tencent.qqmusicmac"
}

/// 中文按子串找，英文按整词找：`border` 里没有 `order`，`postpone` 也不是 `post`。
fn mentions(text: &str, words: &[&str]) -> bool {
    words.iter().any(|w| {
        text.match_indices(w).any(|(at, _)| {
            let edge = |c: Option<char>| c.is_none_or(|c| !c.is_ascii_alphanumeric());
            !w.is_ascii()
                || (edge(text.get(..at).and_then(|s| s.chars().next_back()))
                    && edge(
                        text.get(at.saturating_add(w.len())..)
                            .and_then(|s| s.chars().next()),
                    ))
        })
    })
}

/// 写字、整理用的系统应用：回车只是换行、改名或打开，发不出去任何东西。
const QUIET: [&str; 14] = [
    "com.apple.finder",
    "com.apple.notes",
    "com.apple.textedit",
    "com.apple.ical",
    "com.apple.reminders",
    "com.apple.iwork.pages",
    "com.apple.iwork.numbers",
    "com.apple.iwork.keynote",
    "com.apple.preview",
    "com.apple.calculator",
    "com.apple.dictionary",
    "com.apple.maps",
    "com.apple.music",
    "com.apple.freeform",
];

/// 按键的后果看按在哪里。回车在搜索框里是查找，在备忘录里是换行，在别处可能就是发送。
/// 拿不准时按发送算。
fn classify_key(key: &str, into: &str, app: &str) -> RiskClass {
    let key = key.to_lowercase();
    let parts: Vec<&str> = key.split('+').filter(|s| !s.is_empty()).collect();
    let last = parts.last().copied().unwrap_or_default();
    let held = |names: &[&str]| parts.iter().any(|p| names.contains(p));
    let cmd = held(&["cmd", "command", "meta", "ctrl", "control"]);
    let shift = held(&["shift"]);
    let into = into.to_lowercase();
    match last {
        "return" | "enter" => {
            let find = [
                "搜索",
                "查找",
                "网址",
                "地址",
                "search",
                "find",
                "address",
                "url",
                "axsearchfield",
            ];
            if !cmd && find.iter().any(|w| into.contains(w)) {
                RiskClass::Navigate
            } else if !cmd && (shift || QUIET.contains(&app.to_lowercase().as_str())) {
                RiskClass::Reversible
            } else {
                RiskClass::Irreversible
            }
        }
        // 在输入框里是删掉一行字，撤得回来；在文件列表里才是移到废纸篓。
        "delete" | "backspace" | "forwarddelete" if cmd => {
            if into.contains("axtext") && !shift {
                RiskClass::Reversible
            } else {
                RiskClass::Destructive
            }
        }
        // ⌘Q 是正常退出，没保存的内容由应用自己拦下来问；⇧⌘Q 是注销整台电脑。
        "space" if mentions(&into, &DESTRUCTIVE) => RiskClass::Destructive,
        "space" if mentions(&into, &OUTWARD) => RiskClass::Irreversible,
        "q" if cmd && shift => RiskClass::Destructive,
        "d" if cmd && shift => RiskClass::Irreversible,
        _ => RiskClass::Navigate,
    }
}

fn classify_verb(verb: &str) -> RiskClass {
    match verb {
        "read" | "read_value" | "read_clipboard" => RiskClass::Read,
        "click" | "scroll" | "press_key" | "switch_window" | "switch_tab" | "open_app"
        | "launch_url" | "invoke_menu" | "focus_window" | "arrange_window" | "quit_app" => {
            RiskClass::Navigate
        }
        "type" | "set_value" | "rename" | "move_file" | "save" | "create_note" | "check"
        | "undo" => RiskClass::Reversible,
        "send" | "submit" | "upload" | "overwrite" | "share" | "post" | "publish" => {
            RiskClass::Irreversible
        }
        "delete" | "trash" | "clear" | "quit_unsaved" | "format" => RiskClass::Destructive,
        _ => RiskClass::Destructive,
    }
}

/// 是否为已知动词；未知动词由闸门以 `unsupported_capability` 拒绝。
pub fn is_known_verb(verb: &str) -> bool {
    matches!(
        verb,
        "read"
            | "read_value"
            | "read_clipboard"
            | "click"
            | "scroll"
            | "press_key"
            | "switch_window"
            | "switch_tab"
            | "open_app"
            | "quit_app"
            | "launch_url"
            | "invoke_menu"
            | "focus_window"
            | "arrange_window"
            | "type"
            | "set_value"
            | "rename"
            | "move_file"
            | "save"
            | "create_note"
            | "check"
            | "undo"
            | "send"
            | "submit"
            | "upload"
            | "overwrite"
            | "share"
            | "post"
            | "publish"
            | "delete"
            | "trash"
            | "clear"
            | "quit_unsaved"
            | "format"
    )
}

/// 自动重试仅限幂等动词；外发与破坏性动作禁止。
pub fn is_idempotent(verb: &str) -> bool {
    matches!(
        verb,
        "read" | "read_value" | "read_clipboard" | "scroll" | "focus_window"
    )
}

/// 派发后等待核验的时限。应用冷启动比控件回读慢一个量级。
pub fn verify_timeout_ms(verb: &str) -> u64 {
    match verb {
        "open_app" | "launch_url" | "undo" => 10_000,
        // 应用收尾要一点时间；拖得更久，多半是在等用户决定要不要保存。
        "quit_app" => 6_000,
        // 网页响应点击常要等一次网络往返。
        "click" | "invoke_menu" | "press_key" => 3_000,
        _ => crate::engine::VERIFY_TIMEOUT_MS,
    }
}

/// The verification budget starts after a requested hold. Invalid durations
/// must not silently turn into a tap, a repeat or a longer-lived permit.
pub(crate) fn hold_ms(intent: &ActionIntent) -> Option<u64> {
    let Some(raw) = intent.params.get("hold") else {
        return Some(0);
    };
    if !matches!(intent.verb.as_str(), "press_key" | "click") {
        return None;
    }
    let ms = raw.parse::<u64>().ok()?;
    ((200..=5000).contains(&ms) && *raw == ms.to_string()).then_some(ms)
}

pub(crate) fn unsupported(intent: &ActionIntent) -> Option<&'static str> {
    if !is_known_verb(&intent.verb) {
        return Some("平台不支持该动作类型");
    }
    hold_ms(intent)
        .is_none()
        .then_some("按住时间须为 200 到 5000 毫秒")
}

pub fn needs_confirmation(risk: RiskClass) -> bool {
    matches!(risk, RiskClass::Irreversible | RiskClass::Destructive)
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    fn tap(app: &str, grounding: &str, note: &str) -> RiskClass {
        let intent = serde_json::json!({
            "id": "a", "taskId": "t", "instrRev": 0, "verb": "click",
            "target": { "kind": "point", "label": note, "appId": app },
            "params": { "grounding": grounding, "note": note },
            "expectedEffect": "", "basis": { "obsSeq": 0, "instrRev": 0 }
        });
        classify(&serde_json::from_value(intent).unwrap())
    }

    /// 画面上的一处，读得出字就照字判断；读不出来时，聊天应用里和说不清是什么的都先问。
    #[test]
    fn a_spot_nobody_can_read_is_asked_about_only_where_it_can_send() {
        let music = "com.tencent.QQMusicMac";
        assert!(tap(music, "visual", "播放全部") < RiskClass::Irreversible);
        assert!(tap(music, "blind", "播放按钮") < RiskClass::Irreversible);
        assert_eq!(tap(music, "blind", ""), RiskClass::Irreversible);
        assert_eq!(tap(music, "blind", "发送按钮"), RiskClass::Irreversible);
        assert_eq!(
            tap("com.tencent.xinWeChat", "blind", "右下角的图标"),
            RiskClass::Irreversible
        );
        assert_eq!(
            tap("com.apple.Safari", "blind", "提交订单"),
            RiskClass::Irreversible
        );
    }

    #[test]
    fn resizing_a_window_needs_no_permission() {
        assert_eq!(classify_verb("arrange_window"), RiskClass::Navigate);
    }

    #[test]
    fn a_drag_is_judged_by_where_it_lands_and_a_right_click_only_opens_a_menu() {
        let act = |app: &str, label: &str, params: serde_json::Value| {
            let intent = serde_json::json!({
                "id": "a", "taskId": "t", "instrRev": 0, "verb": "click",
                "target": { "kind": "element", "label": label, "appId": app },
                "params": params,
                "expectedEffect": "", "basis": { "obsSeq": 0, "instrRev": 0 }
            });
            classify(&serde_json::from_value(intent).unwrap())
        };
        let onto = |name: &str| serde_json::json!({"onto": "2", "onto_name": name});
        let finder = "com.apple.finder";
        assert_eq!(
            act(finder, "报告.pdf", onto("废纸篓")),
            RiskClass::Destructive
        );
        assert_eq!(act(finder, "报告.pdf", onto("文稿")), RiskClass::Reversible);
        assert_eq!(
            act("com.tencent.xinWeChat", "报告.pdf", onto("文件传输助手")),
            RiskClass::Irreversible
        );
        let right = serde_json::json!({"button": "right"});
        assert_eq!(act(finder, "删除记录.txt", right), RiskClass::Navigate);
    }
}
