//! 观察栅栏：在观察上求值 `expected_effect` 谓词。
//!
//! 支援的谓词语法（确定性、核心内代码，不由模型生成）：
//! - `element_value("<id>") == "<text>"`
//! - `element_exists(role="<role>", label="<label>")`
//! - `app_frontmost("<bundle-or-app-id>")`
//! - 以上任意几条用 ` && ` 相连：全部成立才算成立，任一不成立即不成立
//!
//! 其余一律 `Inconclusive`，由核心按 `needs_review` 处理，绝不默认成功。

use fuyaprotocol::{Completeness, Observation};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Verified,
    Violated,
    Inconclusive,
}

fn unquote(s: &str) -> &str {
    s.trim().trim_matches('"')
}

/// 解析 `name(args)` 形式的谓词，返回 (名称, 参数原文)。
fn split_call(expr: &str) -> Option<(&str, &str)> {
    let expr = expr.trim();
    let open = expr.find('(')?;
    let close = expr.rfind(')')?;
    if close <= open || close.saturating_add(1) != expr.len() {
        return None;
    }
    Some((
        expr.get(..open)?.trim(),
        expr.get(open.saturating_add(1)..close)?.trim(),
    ))
}

fn parse_kv(args: &str) -> Option<(&str, &str)> {
    let idx = args.find('=')?;
    Some((
        args.get(..idx)?.trim(),
        unquote(args.get(idx.saturating_add(1)..)?),
    ))
}

/// 在引号之外按 `&&` 切分；引号内的内容属于值。
fn conjuncts(expr: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let (mut start, mut quoted) = (0usize, false);
    for (i, c) in expr.char_indices() {
        if c == '"' {
            quoted = !quoted;
        }
        if !quoted
            && i >= start
            && let Some(rest) = expr.get(i..).and_then(|r| r.strip_prefix("&&"))
        {
            out.extend(expr.get(start..i));
            start = expr.len().saturating_sub(rest.len());
        }
    }
    out.extend(expr.get(start..));
    out
}

pub fn evaluate(expected_effect: &str, obs: &Observation) -> Verdict {
    let mut all = Verdict::Verified;
    for part in conjuncts(expected_effect) {
        match evaluate_one(part, obs) {
            Verdict::Violated => return Verdict::Violated,
            Verdict::Inconclusive => all = Verdict::Inconclusive,
            Verdict::Verified => {}
        }
    }
    all
}

fn evaluate_one(expr: &str, obs: &Observation) -> Verdict {
    let expr = expr.trim();
    if let Some(eq) = expr.find("==") {
        let (Some(subject), Some(rhs)) = (
            expr.get(..eq).map(str::trim),
            expr.get(eq.saturating_add(2)..).map(str::trim),
        ) else {
            return Verdict::Inconclusive;
        };
        let Some((name, args)) = split_call(subject) else {
            return Verdict::Inconclusive;
        };
        return match name {
            "element_value" => eval_element_value(args, unquote(rhs), obs),
            _ => Verdict::Inconclusive,
        };
    }
    let Some((name, args)) = split_call(expr) else {
        return Verdict::Inconclusive;
    };
    match name {
        "element_exists" => eval_element_exists(args, obs),
        "app_frontmost" => eval_app_frontmost(args, obs),
        _ => Verdict::Inconclusive,
    }
}

fn tree_covers(obs: &Observation, element_id: &str) -> bool {
    let Some(tree) = &obs.tree else {
        return false;
    };
    if tree.completeness == Completeness::Complete {
        return true;
    }
    tree.covers
        .iter()
        .any(|c| c == element_id || element_id.starts_with(&format!("{c}.")) || c == "*")
}

fn eval_element_value(inner: &str, want: &str, obs: &Observation) -> Verdict {
    let id = unquote(inner);
    let Some(tree) = &obs.tree else {
        return Verdict::Inconclusive;
    };
    let Some(el) = tree.elements.iter().find(|e| e.id == id) else {
        return if tree.completeness == Completeness::Complete {
            Verdict::Violated
        } else {
            Verdict::Inconclusive
        };
    };
    if !tree_covers(obs, id) && tree.completeness != Completeness::Complete {
        return Verdict::Inconclusive;
    }
    match el.value.as_deref() {
        Some(v) if v == want => Verdict::Verified,
        Some(_) => Verdict::Violated,
        None => Verdict::Inconclusive,
    }
}

fn eval_element_exists(args: &str, obs: &Observation) -> Verdict {
    let Some((key, want)) = parse_kv(args) else {
        return Verdict::Inconclusive;
    };
    let Some(tree) = &obs.tree else {
        return Verdict::Inconclusive;
    };
    let found = match key {
        "role" => tree.elements.iter().any(|e| e.role == want),
        "label" => tree.elements.iter().any(|e| e.label == want),
        _ => return Verdict::Inconclusive,
    };
    if found {
        Verdict::Verified
    } else if tree.completeness == Completeness::Complete {
        Verdict::Violated
    } else {
        Verdict::Inconclusive
    }
}

fn eval_app_frontmost(args: &str, obs: &Observation) -> Verdict {
    let want = unquote(args);
    if obs.app_id == want {
        Verdict::Verified
    } else {
        Verdict::Violated
    }
}
