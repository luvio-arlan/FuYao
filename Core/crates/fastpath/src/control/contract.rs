//! The command says what to do. The plan records how little the host may
//! do and lets it verify the exact literal against the original UTF-8 bytes.
use crate::{Command, Context, Scope, Turn};
use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum FormAction {
    Preview,
    RequestField,
    Fill,
    SaveDraft,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ValueSource {
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FormPlan {
    pub action: FormAction,
    pub allow_submit: bool,
    pub explicit_limit: bool,
    pub values: Vec<ValueSource>,
}

fn source(raw: &str, value: &str) -> Option<ValueSource> {
    if value.is_empty() || value.chars().any(char::is_control) {
        return None;
    }
    let mut positions = raw.match_indices(value).map(|(i, _)| i);
    let first = positions.next()?;
    // If the value also occurs in the instruction, only a single explicitly
    // quoted occurrence is unambiguous. Never guess by taking the first hit.
    let start = if positions.next().is_none() {
        first
    } else {
        let mut quoted = raw.match_indices(value).filter_map(|(i, _)| {
            let left = raw[..i].chars().next_back()?;
            let right = raw[i + value.len()..].chars().next()?;
            matches!(
                (left, right),
                ('「', '」') | ('“', '”') | ('‘', '’') | ('"', '"') | ('《', '》')
            )
            .then_some(i)
        });
        let at = quoted.next()?;
        if quoted.next().is_some() {
            return None;
        }
        at
    };
    Some(ValueSource {
        start,
        end: start + value.len(),
    })
}

pub(crate) fn constrain(raw: &str, ctx: &Context, mut turn: Turn) -> Turn {
    use FormAction::*;
    if matches!(turn.scope, Scope::Ask | Scope::Web)
        || matches!(
            turn.parsed.commands.as_slice(),
            [Command::TypeText { .. } | Command::Stop]
        )
    {
        return turn;
    }
    let limits = fuyacontrol::draft::limits(raw);
    let mut plan = FormPlan {
        action: Preview,
        allow_submit: false,
        explicit_limit: limits.no_submit,
        values: vec![],
    };
    if turn.scope == Scope::Guide {
        if limits.read_only || limits.no_submit {
            turn.form = Some(plan);
        }
        return turn;
    }
    let screen = !ctx.has_attachments
        && ctx.tables.is_empty()
        && ctx.quote_lens.is_none()
        && ctx.todo_lens.is_none();
    let action = match turn.parsed.commands.as_slice() {
        _ if limits.read_only => Preview,
        _ if !turn.parsed.unresolved.is_empty() => {
            let mismatched = raw.split_once('是').is_some_and(|(left, _)| {
                fuyacontrol::known_field(left.trim().trim_start_matches("我的"))
            });
            if turn.scope != Scope::Form && !limits.no_submit && !mismatched {
                return turn;
            }
            Preview
        }
        [
            Command::Fill {
                fields,
                sheet: false,
                worksheet: None,
            },
            tail @ ..,
        ] if screen && !fields.is_empty() => {
            let save = matches!(tail, [Command::Click { label }] if fuyacontrol::draft::label(&fuyacontrol::key(label)));
            let spans: Option<Vec<_>> = fields.iter().map(|f| source(raw, &f.text)).collect();
            if (tail.is_empty() || save)
                && let Some(spans) = spans
                && spans.windows(2).all(|pair| pair[0].end <= pair[1].start)
            {
                plan.values = spans;
                if save {
                    SaveDraft
                } else {
                    turn.scope = Scope::Form;
                    Fill
                }
            } else {
                Preview
            }
        }
        [Command::RequestField { .. }] => RequestField,
        [Command::Click { label }] if fuyacontrol::draft::label(&fuyacontrol::key(label)) => {
            if screen {
                SaveDraft
            } else {
                Preview
            }
        }
        _ if limits.no_submit => Preview,
        _ => return turn,
    };
    if action == Preview {
        let scope = if turn.scope == Scope::Form {
            Scope::Form
        } else {
            Scope::Guide
        };
        turn = Turn::read_only(scope, raw);
    }
    plan.action = action;
    turn.form = Some(plan);
    turn
}
