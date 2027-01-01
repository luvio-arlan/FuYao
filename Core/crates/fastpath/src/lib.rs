//! 中文优先快路：把一句话读成确定的指令，读不准就说读不准。
//!
//! 规则按槽位组合，应用名、供应商名、人名都由平台以词表传入，核心不含平台名称。
//! 任何一段没读懂都会进 `unresolved`，由上层升级或询问，绝不把半句当整句执行。

mod calculate;
mod control;
mod names;
mod num;
mod office;
mod route;
mod rules;
mod sites;
mod sketch;
mod voice_draft;

pub use control::{CompletionGoal, FormAction, FormPlan, ValueSource, completion_goal};
pub use route::{Scope, Turn, resolve};
pub use rules::parse;
pub use voice_draft::voice_draft;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FieldValue {
    pub label: String,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Guide {
    Numbers,
    Fields,
    Words,
    Hide,
    NextPage,
    PreviousPage,
    WalkNext,
    WalkBack,
    WalkRepeat,
    WalkEnd,
    NextField,
    PreviousField,
    ReadSelection,
    ReadAnswer,
    ContinueReading,
    CopyAnswer,
    ReadNumbers,
    ReadMoreNumbers,
    ChooseFiles,
    SelectedFiles,
    ListFiles,
    DetachLast,
    DetachAll,
    Settings,
    Mute,
    Help,
    NewTask,
    ModelSettings,
    ModelInfo,
    UseLocalModel,
    CommandsOnly,
    CheckCells,
    BlankCells,
    OpenCopy,
    UndoCopy,
    UndoFill,
    UndoFields,
    RevealCopy,
    ShowDetails,
    HideDetails,
    ShowGaps,
    NextEdits,
    PreviousEdits,
}

use fuyaevidence::{QuoteLens, TodoLens};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppName {
    pub id: String,
    pub names: Vec<String>,
}

/// 平台给出的词表与当前任务状态。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Context {
    pub apps: Vec<AppName>,
    /// Presence alone resolves read-only attachment requests. Paths stay local.
    pub has_attachments: bool,
    /// An ordered, locally narrated list of targets in a single window.
    pub walking: bool,
    /// 屏幕上此刻有扶摇画的东西。「改成蓝色」「擦掉」只有这时才是说它。
    pub drawing: bool,
    /// 上一句就是在画。这时的「撤销」撤的是那一笔，不是更早对应用做的事。
    pub sketched: bool,
    /// Basenames only. Never promote a directory or a guessed file to an attachment.
    pub tables: Vec<String>,
    /// Ordered attachment basenames for explicit report scope. No paths.
    pub documents: Vec<String>,
    /// 本任务已选定的应用，用于「备忘录换成提醒事项」这类改口。
    pub chosen: Vec<String>,
    pub quote_lens: Option<QuoteLens>,
    pub todo_lens: Option<TodoLens>,
    pub suppliers: Vec<String>,
    pub items: Vec<String>,
    pub owners: Vec<String>,
    /// 目前缺运费的供应商；只有一家时可以省略主语。
    pub missing_shipping: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum Command {
    /// `settled`：即使后面继续说，这个目标也不会再变长或变样，可以提前执行。
    OpenApp {
        app_id: String,
        name: String,
        settled: bool,
    },
    RemoveApp {
        app_id: String,
        name: String,
    },
    /// 正常退出，和菜单里的「退出」一样。`app_id` 为空表示用户眼前这一个。
    QuitApp {
        app_id: String,
        name: String,
    },
    OpenUrl {
        url: String,
    },
    Search {
        query: String,
        app_id: Option<String>,
    },
    Menu {
        command: String,
    },
    Scroll {
        direction: String,
        amount: String,
    },
    Click {
        label: String,
    },
    /// An absolute one-based row position in a visible native table.
    TableRow {
        number: u32,
        point: bool,
    },
    /// Both the record and the control must match in the same fresh view.
    AtRow {
        label: String,
        within: String,
        point: bool,
    },
    TypeText {
        text: String,
    },
    Guide {
        mode: Guide,
    },
    Pick {
        number: u16,
    },
    Point {
        label: String,
    },
    PressKey {
        key: String,
    },
    /// A missing value is collected locally after resolving exactly one
    /// named field. No provider sees the reply or supplies a default.
    RequestField {
        label: String,
    },
    Fill {
        fields: Vec<FieldValue>,
        sheet: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        worksheet: Option<String>,
    },
    MergeSheet {
        /// No key means a local question. A model never gets to choose it.
        #[serde(skip_serializing_if = "Option::is_none")]
        key: Option<String>,
        /// A role such as "this term's roster" requires confirmation even
        /// if there is only one plausible file.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        verify_template: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        source: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        template: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        sheet: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        source_sheet: Option<String>,
    },
    /// One-based voice order is converted to zero-based attachment slots.
    /// An empty selection never means "all".
    ReportInputs {
        indices: Vec<usize>,
    },
    Quotes,
    Todos,
    QuoteLens {
        lens: QuoteLens,
    },
    TodoLens {
        lens: TodoLens,
    },
    Fact {
        subject: String,
        value: String,
    },
    /// Only the complete current attachment set. If the user specified
    /// a quantity, the platform must compare it before showing confirmation.
    Trash {
        #[serde(skip_serializing_if = "Option::is_none")]
        count: Option<usize>,
    },
    /// 在屏幕上画一笔，不碰任何应用。`size` 是相对平常大小的百分比。
    Sketch {
        shape: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        color: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        text: Option<String>,
        size: u16,
    },
    /// 改上一笔：颜色、大小（百分比）、位置（画布单位）。
    Restyle {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        color: Option<String>,
        scale: u16,
        dx: i16,
        dy: i16,
    },
    EraseSketch {
        all: bool,
    },
    Undo,
    Stop,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Parse {
    pub commands: Vec<Command>,
    /// 没读懂的原话片段。非空时不得把任务报为完整。
    pub unresolved: Vec<String>,
}
