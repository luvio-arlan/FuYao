//! Short, explicit utterances. Keep values in the original script and case. A
//! multi-field command is a single plan, never a prefix followed by a guess.

use crate::{Command, Context, FieldValue, Guide, names::app_list, num::chinese};

mod assignment;
mod contract;
pub(crate) use contract::constrain;
pub use contract::{FormAction, FormPlan, ValueSource};
mod completion;
pub use completion::{CompletionGoal, completion_goal};
mod row;
pub(crate) use row::at_row;
mod form;
mod workbook;
pub(crate) use assignment::declared;
use assignment::fields;
pub(crate) use form::{draft_only, missing_value};
pub(crate) use workbook::attached_match;

/// Asking which backend is active must never contact that backend.
pub(crate) fn asks_model(lower: &str) -> bool {
    matches!(
        lower.trim_end_matches(['？', '?', '。', '！', '!', '.', ' ']),
        "当前模型"
            | "现在用的什么模型"
            | "现在用的是什么模型"
            | "你是什么模型"
            | "在用哪个模型"
            | "正在用什么模型"
            | "我用的是什么模型"
            | "我现在用的是什么模型"
            | "current model"
            | "which model is active"
            | "what model are you using"
            | "which model are you using"
            | "what model is active"
            | "what's the current model"
            | "which model is running"
            | "what model is running"
            | "which model are you"
            | "你在用哪个模型"
            | "你现在用的是什么模型"
            | "你用的是什么模型"
            | "现在是什么模型"
            | "当前用的是哪个模型"
            | "which model am i using"
            | "what model am i using"
            | "what model are you"
    )
}

pub(crate) fn read(input: &str, ctx: &Context) -> Option<Vec<Command>> {
    let input = prefix(input, &["please ", "fuyao, ", "fuyao "])
        .unwrap_or(input)
        .trim();
    if let Some(raw) = prefix(
        input,
        &["输入", "打字", "type ", "dictate ", "insert text "],
    ) {
        let text = literal(raw.trim_start_matches(['：', ':', ' ']));
        if !text.is_empty() && !text.starts_with("框") && !text.starts_with("of ") {
            return Some(vec![Command::TypeText {
                text: text.to_owned(),
            }]);
        }
    }
    let s = input.trim_end_matches(['。', '！', '!', '.', ' ']);
    let lower = s.to_ascii_lowercase();
    let single = |c| Some(vec![c]);
    if let Some(command) = trash_command(&lower, ctx.has_attachments) {
        return single(command);
    }
    let mode = match lower.as_str() {
        "显示编号"
        | "显示号码"
        | "显示数字"
        | "标上编号"
        | "编号"
        | "给按钮编号"
        | "show numbers"
        | "number the controls"
        | "show labels" => Some(Guide::Numbers),
        "显示输入框" | "标出输入框" | "显示表单" | "给输入框编号" | "show fields"
        | "show form fields" => Some(Guide::Fields),
        "识别屏幕文字"
        | "给文字编号"
        | "识别窗口文字"
        | "show text numbers"
        | "number visible text" => Some(Guide::Words),
        "关掉编号" | "隐藏编号" | "取消编号" | "隐藏号码" | "隐藏数字" | "hide numbers"
        | "hide labels" | "hide fields" => Some(Guide::Hide),
        "下一组编号" | "更多编号" | "next numbers" | "more numbers" => {
            Some(Guide::NextPage)
        }
        "上一组编号" | "previous numbers" => Some(Guide::PreviousPage),
        "下一个输入框" | "下个输入框" | "下一栏" | "next field" | "next text field" => {
            Some(Guide::NextField)
        }
        "上一个输入框" | "上个输入框" | "上一栏" | "previous field" | "previous text field" => {
            Some(Guide::PreviousField)
        }
        "读出编号" | "朗读编号" | "读出这些编号" | "read numbers" | "read the numbers"
        | "read labels" => Some(Guide::ReadNumbers),
        "接着读编号" | "继续读编号" | "下一批编号" | "read more numbers" | "read more labels" => {
            Some(Guide::ReadMoreNumbers)
        }
        "朗读回答"
        | "读出回答"
        | "读一下回答"
        | "把回答读出来"
        | "朗读上一条回答"
        | "读出刚才的回答"
        | "读出完整回答"
        | "从头读"
        | "read the answer"
        | "read my answer"
        | "read your answer"
        | "read answer"
        | "read it aloud"
        | "read it out loud"
        | "read the full answer"
        | "read from the start" => Some(Guide::ReadAnswer),
        "继续读"
        | "接着读"
        | "继续朗读"
        | "继续读回答"
        | "接着读回答"
        | "resume reading"
        | "continue reading"
        | "keep reading"
        | "continue reading the answer" => Some(Guide::ContinueReading),
        "复制回答"
        | "复制这条回答"
        | "复制刚才的回答"
        | "复制上一个回答"
        | "copy the answer"
        | "copy your answer"
        | "copy that answer"
        | "copy answer"
        | "copy the last answer" => Some(Guide::CopyAnswer),
        "读出选中内容" | "读出选中文字" | "朗读选中内容" | "朗读选中文字" | "read selection"
        | "read selected text" => Some(Guide::ReadSelection),
        "添加文件" | "选择附件" | "添加附件" | "选择文件" | "attach files" | "add files"
        | "choose files" => Some(Guide::ChooseFiles),
        "使用选中的文件"
        | "使用所选文件"
        | "添加选中的文件"
        | "添加所选文件"
        | "使用访达里选中的文件"
        | "把选中的文件加进来"
        | "attach selected files"
        | "use selected files"
        | "use the selected files"
        | "attach finder selection" => Some(Guide::SelectedFiles),
        "查看附件"
        | "列出附件"
        | "读出附件名"
        | "show attachments"
        | "list attachments"
        | "read attachment names" => Some(Guide::ListFiles),
        "移除最后一个附件"
        | "移除最后一份附件"
        | "去掉最后一个附件"
        | "remove last attachment"
        | "remove the last attachment" => Some(Guide::DetachLast),
        "移除所有附件" | "清空附件" | "clear attachments" | "remove all attachments" => {
            Some(Guide::DetachAll)
        }
        "设置"
        | "偏好设置"
        | "打开扶摇设置"
        | "打开扶摇的设置"
        | "settings"
        | "open settings"
        | "open fuyao settings"
        | "preferences" => Some(Guide::Settings),
        _ if asks_model(&lower) => Some(Guide::ModelInfo),
        "切换到本机模型"
        | "切到本机模型"
        | "使用本机模型"
        | "用本机模型"
        | "切换到本地模型"
        | "使用本地模型"
        | "用本地模型"
        | "use the local model"
        | "use local model"
        | "switch to the local model"
        | "use the on-device model"
        | "switch to the on-device model" => Some(Guide::UseLocalModel),
        "只用本机指令"
        | "切换到本机指令"
        | "仅本机指令"
        | "仅使用本机指令"
        | "local commands only"
        | "use local commands only" => Some(Guide::CommandsOnly),
        "模型设置"
        | "打开模型设置"
        | "切换模型"
        | "选择模型"
        | "更换模型"
        | "model settings"
        | "open model settings"
        | "switch models"
        | "choose a model" => Some(Guide::ModelSettings),
        "停止听写" | "关麦" | "关闭麦克风" | "停止聆听" | "stop listening" | "mute microphone" => {
            Some(Guide::Mute)
        }
        "语音指令" | "显示指令" | "有哪些指令" | "你能做什么" | "show commands"
        | "voice commands" | "what can i say" => Some(Guide::Help),
        "新任务" | "开始新任务" | "new task" | "start a new task" => Some(Guide::NewTask),
        "stop" | "stop now" | "cancel" | "never mind" | "nevermind" | "pause" | "别点"
        | "停一下" | "先停下" | "赶紧停" | "暂停" | "暂停一下" | "快停" | "别动" | "停止操作"
        | "stop it" | "stop please" => return single(Command::Stop),
        "打开副本"
        | "打开刚才的副本"
        | "打开填好的表格"
        | "打开填好的表"
        | "打开生成的文件"
        | "打开结果文件"
        | "open the copy"
        | "open copy"
        | "open the filled spreadsheet"
        | "open the result file" => Some(Guide::OpenCopy),
        "显示副本位置"
        | "在访达中显示副本"
        | "在访达里显示副本"
        | "show copy in finder"
        | "show the copy in finder"
        | "reveal the copy" => Some(Guide::RevealCopy),
        "查看明细" | "展开明细" | "看一下明细" | "查看填写明细" | "显示明细" | "看明细"
        | "show details" | "show the changes" | "show changes" | "view details" => {
            Some(Guide::ShowDetails)
        }
        "查看未匹配"
        | "哪些行没匹配"
        | "哪几行没匹配"
        | "哪些没填"
        | "查看未填写项"
        | "未匹配的行"
        | "show unmatched rows"
        | "show skipped cells"
        | "show exceptions" => Some(Guide::ShowGaps),
        "下一页明细" | "明细下一页" | "next changes" | "next edits" => {
            Some(Guide::NextEdits)
        }
        "上一页明细" | "明细上一页" | "previous changes" | "previous edits" => {
            Some(Guide::PreviousEdits)
        }
        "收起明细" | "隐藏明细" | "关闭明细" | "hide details" | "close details" => {
            Some(Guide::HideDetails)
        }
        "撤销表单填写"
        | "撤销表单"
        | "撤销这张表单"
        | "撤销这些输入框"
        | "undo these fields"
        | "undo the form"
        | "undo form"
        | "undo form fill"
        | "undo this form"
        | "undo form filling" => Some(Guide::UndoFields),
        "撤销填写"
        | "撤销这次填写"
        | "撤销刚才的填写"
        | "undo the fill"
        | "undo that fill"
        | "undo this fill"
        | "undo the last fill" => Some(Guide::UndoFill),
        "撤销副本" | "撤销这个副本" | "undo the copy" | "undo that copy" => {
            Some(Guide::UndoCopy)
        }
        "undo" | "undo that" | "take that back" => return single(Command::Undo),
        "compare quotes" | "compare supplier quotes" | "compare these quotes" => {
            return single(Command::Quotes);
        }
        "extract action items" | "summarize action items" | "list action items" => {
            return single(Command::Todos);
        }
        _ => None,
    };
    if let Some(mode) = mode {
        return single(Command::Guide { mode });
    }
    if let Some(key) = key(&lower) {
        return single(Command::PressKey { key: key.into() });
    }
    if let Some(command) = menu(&lower) {
        return single(Command::Menu {
            command: command.into(),
        });
    }
    if let Some((direction, amount)) = scroll(&lower) {
        return single(Command::Scroll {
            direction: direction.into(),
            amount: amount.into(),
        });
    }
    if let Some(label) = pointing(s) {
        return single(Command::Point { label });
    }
    if input.ends_with(['?', '？']) {
        return None;
    }
    if let Some(command) = workbook::matching(s) {
        return single(command);
    }
    if let Some(fill) = fields(input, ctx) {
        return single(fill);
    }
    // Explicitly scoped cell batches are all-or-nothing. A malformed
    // address must not turn this into a desktop task or a model request.
    if let Some(parts) = segments(input)
        && parts.len() > 1
        && parts.first().and_then(|s| workbook::clause(s)).is_some()
        && (parts
            .iter()
            .skip(1)
            .any(|s| prefix(s, &["fill ", "set cell "]).is_some())
            || ["填入", "填写", "改成", "改为", "写入"]
                .iter()
                .any(|v| input.contains(v)))
    {
        return single(Command::Guide {
            mode: Guide::CheckCells,
        });
    }

    let pick = prefix(
        s,
        &[
            "点击编号",
            "点编号",
            "选择编号",
            "点击第",
            "选第",
            "点第",
            "点击",
            "点一下",
            "选中",
            "选择",
            "点",
            "按一下",
            "click number ",
            "choose number ",
            "select number ",
            "click ",
            "tap ",
            "choose ",
            "select ",
        ],
    );
    if let Some(t) = pick {
        let raw = t.trim().trim_end_matches(['号', '个']).trim();
        if let Some(number) = ordinal(raw) {
            return single(Command::Pick { number });
        }
    }
    if let Some(t) = prefix(s, &["click on ", "click ", "tap ", "focus "]) {
        let t = prefix(t, &["the "]).unwrap_or(t);
        let t = suffix(t, &[" button", " field"]).unwrap_or(t);
        return label(t).map(|label| vec![Command::Click { label }]);
    }
    if let Some(q) = prefix(s, &["search for ", "search the web for "]) {
        if !q.trim().is_empty() && !compound(q) {
            return single(Command::Search {
                query: literal(q).to_owned(),
                app_id: None,
            });
        }
        return None;
    }
    if let Some(t) = prefix(s, &["open ", "launch ", "quit ", "exit "]) {
        let quit = lower.starts_with("quit ") || lower.starts_with("exit ");
        let list = app_list(t.trim(), ctx);
        if !list.unresolved.is_empty() || list.hits.is_empty() {
            return None;
        }
        return Some(
            list.hits
                .into_iter()
                .map(|(h, settled)| {
                    if quit {
                        Command::QuitApp {
                            app_id: h.id,
                            name: h.name,
                        }
                    } else {
                        Command::OpenApp {
                            app_id: h.id,
                            name: h.name,
                            settled,
                        }
                    }
                })
                .collect(),
        );
    }
    None
}

/// Only imperative whole-set moves. A title, a negation, a question,
/// a quoted example or a partial selection is never expanded to every file.
fn trash_command(s: &str, attached: bool) -> Option<Command> {
    if matches!(
        s,
        "move these files to trash" | "move these files to the trash"
    ) {
        return Some(Command::Trash { count: None });
    }
    let object = if let Some(name) = s.strip_prefix("删除").or_else(|| s.strip_prefix("删掉")) {
        name
    } else {
        let name = s.strip_prefix('把').or_else(|| s.strip_prefix('将'))?;
        [
            "移到废纸篓",
            "移入废纸篓",
            "放进废纸篓",
            "放入废纸篓",
            "扔进废纸篓",
            "删除",
            "删掉",
        ]
        .iter()
        .find_map(|verb| name.strip_suffix(verb))?
    };
    let object = object.trim();
    // 「它」只有在手边真有附件时才指附件，否则留给模型结合上下文去认。
    if attached {
        match object {
            "它" | "这个" | "这份" | "这个附件" | "这个文件" | "这份文件" | "这份材料"
            | "这份报价" | "这份文档" | "这份文稿" => {
                return Some(Command::Trash { count: Some(1) });
            }
            "它们" | "这些" | "附件" | "这些附件" | "所有附件" | "全部附件" => {
                return Some(Command::Trash { count: None });
            }
            _ => {}
        }
    }
    let noun = ["文件", "材料", "资料", "报价单", "报价", "文稿", "文档"]
        .iter()
        .find_map(|suffix| object.strip_suffix(suffix))?;
    if matches!(noun, "这些" | "所有" | "全部" | "全部的" | "所有的") {
        return Some(Command::Trash { count: None });
    }
    let literal = noun.strip_prefix('这')?.strip_suffix(['个', '份'])?.trim();
    if !(1..=4).contains(&literal.chars().count()) {
        return None;
    }
    let count = if literal.chars().all(|c| c.is_ascii_digit()) {
        literal.parse::<usize>().ok()?
    } else {
        usize::try_from(chinese(literal)?).ok()?
    };
    (count > 0).then_some(Command::Trash { count: Some(count) })
}

fn prefix<'a>(s: &'a str, names: &[&str]) -> Option<&'a str> {
    names.iter().find_map(|n| {
        if s.get(..n.len())?.eq_ignore_ascii_case(n) {
            s.get(n.len()..)
        } else {
            None
        }
    })
}
fn suffix<'a>(s: &'a str, names: &[&str]) -> Option<&'a str> {
    names.iter().find_map(|n| {
        let i = s.len().checked_sub(n.len())?;
        if s.get(i..)?.eq_ignore_ascii_case(n) {
            s.get(..i)
        } else {
            None
        }
    })
}
fn literal(s: &str) -> &str {
    let s = s.trim();
    [
        ('「', '」'),
        ('“', '”'),
        ('‘', '’'),
        ('"', '"'),
        ('\'', '\''),
        ('《', '》'),
    ]
    .into_iter()
    .find_map(|(l, r)| s.strip_prefix(l)?.strip_suffix(r))
    .unwrap_or(s)
}

fn compound(s: &str) -> bool {
    let l = s.to_ascii_lowercase();
    [
        "然后",
        "再点击",
        "并发送",
        "并提交",
        " and then ",
        " then ",
        " and send",
        " and click",
        " and submit",
        " and open",
        " and type",
    ]
    .iter()
    .any(|p| l.contains(p))
}

fn label(s: &str) -> Option<String> {
    let t = literal(s);
    (!t.is_empty()
        && t.chars().count() <= 64
        && !t.contains(['\n', ';', '；', '?', '？', '，'])
        && !compound(t))
    .then(|| t.to_owned())
}

pub(crate) fn show_control(s: &str) -> Option<String> {
    let phrase = prefix(s, &["show me "])?.trim_end_matches(['.', '!', '?', ' ']);
    let phrase = prefix(phrase, &["the "]).unwrap_or(phrase);
    let name = suffix(
        phrase,
        &[
            " button",
            " field",
            " checkbox",
            " switch",
            " menu",
            " tab",
            " icon",
            " link",
        ],
    )?;
    label(name)
}

fn pointing(s: &str) -> Option<String> {
    let s = s.trim_end_matches(['?', '？', ' ']);
    if let Some(question) = prefix(s, &["where is ", "where's "])
        && suffix(
            question,
            &[
                " button",
                " field",
                " checkbox",
                " switch",
                " menu",
                " tab",
                " link",
                " icon",
            ],
        )
        .is_none()
    {
        return None;
    }
    let q = prefix(
        s,
        &[
            "标出",
            "指出",
            "圈出",
            "指给我看",
            "point to ",
            "highlight ",
            "where is ",
            "where's ",
            "point out ",
        ],
    )
    .or_else(|| {
        suffix(
            s,
            &[
                "按钮在哪里",
                "按钮在哪儿",
                "按钮在哪",
                "输入框在哪里",
                "输入框在哪",
            ],
        )
    })?;
    let q = prefix(q, &["the "]).unwrap_or(q);
    let q = suffix(
        q,
        &[
            " button",
            " field",
            " checkbox",
            " switch",
            " menu",
            " tab",
            " icon",
            " link",
            "按钮",
            "输入框",
        ],
    )
    .unwrap_or(q);
    label(q)
}

fn ordinal(t: &str) -> Option<u16> {
    let t = t.trim().trim_start_matches('#').to_ascii_lowercase();
    if t.is_empty() || t.len() > 24 {
        return None;
    }
    let n = match t.as_str() {
        "one" | "first" => 1,
        "two" | "second" => 2,
        "three" | "third" => 3,
        "four" | "fourth" => 4,
        "five" | "fifth" => 5,
        "six" | "sixth" => 6,
        "seven" | "seventh" => 7,
        "eight" | "eighth" => 8,
        "nine" | "ninth" => 9,
        "ten" | "tenth" => 10,
        "eleven" => 11,
        "twelve" => 12,
        "thirteen" => 13,
        "fourteen" => 14,
        "fifteen" => 15,
        "sixteen" => 16,
        "seventeen" => 17,
        "eighteen" => 18,
        "nineteen" => 19,
        "twenty" => 20,
        "thirty" => 30,
        "forty" => 40,
        _ => {
            if let Some((a, b)) = t.split_once([' ', '-']) {
                let tens = match a {
                    "twenty" => 20,
                    "thirty" => 30,
                    _ => return None,
                };
                let ones = ordinal(b)?;
                if ones >= 10 {
                    return None;
                }
                tens + ones
            } else if t.chars().all(|c| c.is_ascii_digit()) {
                t.parse().ok()?
            } else {
                u16::try_from(chinese(&t)?).ok()?
            }
        }
    };
    (1..=99).contains(&n).then_some(n)
}

fn key(s: &str) -> Option<&'static str> {
    Some(match s {
        "press tab" | "按制表键" | "按tab" | "按 tab" => "tab",
        "press shift tab" | "press shift+tab" => "shift+tab",
        "press enter" | "press return" | "按回车" | "按回车键" | "回车" | "按下回车" => {
            "return"
        }
        "press escape" | "press esc" | "按退出键" | "按esc" => "escape",
        "press space" | "按空格" | "按空格键" => "space",
        "press backspace" | "按退格键" => "backspace",
        "press up" | "press up arrow" | "按上箭头" => "up",
        "press down" | "press down arrow" | "按下箭头" => "down",
        "press left" | "press left arrow" | "按左箭头" => "left",
        "press right" | "press right arrow" | "按右箭头" => "right",
        "select all" | "全选" | "全部选中" => "cmd+a",
        "copy" | "copy selection" | "复制" | "复制选中内容" => "cmd+c",
        "paste" | "粘贴" => "cmd+v",
        "find on page" | "页内查找" => "cmd+f",
        "focus address bar" | "地址栏" | "选中地址栏" => "cmd+l",
        _ => return None,
    })
}

fn menu(s: &str) -> Option<&'static str> {
    Some(match s {
        "new tab" | "open a new tab" | "open new tab" => "new_tab",
        "close tab" | "close this tab" => "close_tab",
        "close window" | "close this window" => "close_window",
        "next tab" => "next_tab",
        "previous tab" => "prev_tab",
        "go back" => "back",
        "go forward" => "forward",
        "reload" | "refresh" => "reload",
        "zoom in" => "zoom_in",
        "zoom out" => "zoom_out",
        "actual size" => "zoom_reset",
        "minimize" | "minimize window" | "minimize the window" | "minimize this window" => {
            "minimize"
        }
        "make the window smaller" | "make this window smaller" | "shrink the window" => {
            "window_smaller"
        }
        "make the window bigger" | "make the window larger" | "make this window bigger" => {
            "window_larger"
        }
        "maximize" | "maximize the window" | "maximize window" => "window_fill",
        "center the window" | "center window" => "window_center",
        _ => return None,
    })
}
fn scroll(s: &str) -> Option<(&'static str, &'static str)> {
    Some(match s {
        "scroll down" | "page down" => ("down", "page"),
        "scroll up" | "page up" => ("up", "page"),
        "scroll down a little" | "scroll down a bit" => ("down", "little"),
        "scroll up a little" | "scroll up a bit" => ("up", "little"),
        "scroll to the top" | "scroll to top" | "go to the top" => ("up", "end"),
        "scroll to the bottom" | "scroll to bottom" | "go to the bottom" => ("down", "end"),
        _ => return None,
    })
}

/// Splits only outside balanced quotes, so literal punctuation and dictated prose survive.
fn segments(s: &str) -> Option<Vec<&str>> {
    let mut result = Vec::new();
    let (mut start, mut quote) = (0, None);
    for (i, c) in s.char_indices() {
        if let Some(q) = quote {
            if c == q {
                quote = None;
            }
        } else {
            match c {
                '「' => quote = Some('」'),
                '“' => quote = Some('”'),
                '‘' => quote = Some('’'),
                '《' => quote = Some('》'),
                '"' => quote = Some('"'),
                '；' | ';' | '，' | ',' | '\n' | '、' => {
                    result.push(s.get(start..i)?.trim());
                    start = i + c.len_utf8();
                }
                _ => {}
            }
        }
        if result.len() >= 24 {
            return None;
        }
    }
    if quote.is_some() {
        return None;
    }
    result.push(s.get(start..)?.trim());
    Some(result)
}

#[cfg(test)]
mod delivery_tests {
    use super::*;
    use crate::{Scope, resolve};

    #[test]
    fn receipt_actions_require_an_explicit_standalone_request() {
        let ctx = Context::default();
        for (line, mode) in [
            ("打开刚才的副本。", Guide::OpenCopy),
            ("Open the copy.", Guide::OpenCopy),
            ("show the copy in Finder", Guide::RevealCopy),
            ("查看明细", Guide::ShowDetails),
            ("Hide details", Guide::HideDetails),
            ("下一页明细", Guide::NextEdits),
            ("Show unmatched rows", Guide::ShowGaps),
            ("查看未匹配", Guide::ShowGaps),
            ("撤销这次填写", Guide::UndoFill),
            ("Undo that fill", Guide::UndoFill),
            ("Undo the last fill.", Guide::UndoFill),
            ("撤销表单填写", Guide::UndoFields),
            ("Undo these fields", Guide::UndoFields),
            ("撤销副本", Guide::UndoCopy),
            ("Undo the copy", Guide::UndoCopy),
        ] {
            let turn = resolve(line, &ctx, Scope::Auto);
            assert_eq!(turn.scope, Scope::Auto, "{line}");
            assert_eq!(
                turn.parsed.commands,
                vec![Command::Guide { mode }],
                "{line}"
            );
        }
        for line in [
            "怎么打开副本？",
            "How do I open the copy?",
            "打开副本是什么意思",
        ] {
            let turn = resolve(line, &ctx, Scope::Auto);
            assert_ne!(turn.scope, Scope::Auto);
            assert!(turn.parsed.commands.is_empty());
        }
    }
}
