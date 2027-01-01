//! A fresh Accessibility snapshot is not evidence the model saw a control.
//! Keep the view handed to the provider immutable across *all* tool calls
//! returned in that response, including streamed and parallel calls.

use super::{Node, Scene};
use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
};

#[derive(Debug, Clone)]
pub(super) struct Entry {
    // The id already captures the role, identifier, title and parent chain.
    // Retain the unabridged value too. Focus changes alone are expected.
    raw: usize,
    value: Arc<str>,
    press: bool,
    edit: bool,
    modal: bool,
    focused: bool,
}

impl Entry {
    fn matches(&self, n: &Node) -> bool {
        n.enabled
            && n.shown
            && !n.secret
            && n.edit == self.edit
            && n.press == self.press
            && n.modal == self.modal
            && n.value == *self.value
    }
}

type List = Vec<(u32, Option<Entry>)>;

#[derive(Debug, Clone, Default)]
pub(super) struct Publication {
    next: HashMap<u32, Entry>,
    issued: Option<HashMap<u32, Entry>>,
    pending: Vec<(String, List)>,
}

impl Publication {
    pub(super) fn entry(n: &Node) -> (u32, Option<Entry>) {
        (
            n.id,
            (n.enabled && n.shown && !n.secret).then(|| Entry {
                raw: n.raw,
                value: Arc::from(n.value.as_str()),
                press: n.press,
                edit: n.edit,
                modal: n.modal,
                focused: n.focused,
            }),
        )
    }

    fn include(&mut self, list: List) {
        if list
            .iter()
            .any(|(_, e)| e.as_ref().is_some_and(|e| e.focused))
        {
            for entry in self.next.values_mut() {
                entry.focused = false;
            }
        }
        for (id, entry) in list {
            if let Some(entry) = entry {
                self.next.insert(id, entry);
            } else {
                self.next.remove(&id);
            }
        }
    }

    pub(super) fn tell(&mut self, alive: &HashSet<u32>, list: List) {
        self.next.retain(|id, _| alive.contains(id));
        self.include(list);
    }

    pub(super) fn forget(&mut self) {
        self.next.clear();
        self.pending.clear();
        if let Some(issued) = &mut self.issued {
            issued.clear()
        }
    }
}

impl Scene {
    /// Only real search matches can add IDs, and only if the host returns
    /// that exact result. Never parse identifiers out of arbitrary text.
    pub(crate) fn lookup(&mut self, query: &str) -> String {
        let hits = self.matches(query);
        let result = Self::format_matches(query, &hits);
        if !hits.is_empty() && self.publication.pending.len() < 32 {
            let list = hits.into_iter().map(Publication::entry).collect();
            self.publication.pending.push((result.clone(), list));
        }
        result
    }

    pub(crate) fn receive_matches(&mut self, included: impl Fn(&str) -> bool) {
        for (text, list) in std::mem::take(&mut self.publication.pending) {
            if included(&text) {
                self.publication.include(list)
            }
        }
    }

    pub(crate) fn issue(&mut self) {
        let p = &mut self.publication;
        p.pending.clear();
        let issued = p.issued.get_or_insert_with(HashMap::new);
        issued.clear();
        // A delta may omit an unchanged control that moved to another raw slot.
        // Freeze positions at issue time, never at the next bind or last delta.
        for n in &self.nodes {
            if let Some(entry) = p.next.get(&n.id).filter(|e| e.matches(n)) {
                issued.insert(
                    n.id,
                    Entry {
                        raw: n.raw,
                        ..entry.clone()
                    },
                );
            }
        }
    }

    pub(crate) fn issued_raw(&self, id: &str) -> Option<usize> {
        let node = self.node(id)?;
        self.publication
            .issued
            .as_ref()?
            .get(&node.id)
            .filter(|e| e.matches(node))
            .map(|e| e.raw)
    }

    /// Targetless type is allowed only in the same published, unchanged
    /// editor. Explicit e-IDs do not require the caret to have stayed put.
    pub(crate) fn published_focus(&self) -> bool {
        let Some(issued) = &self.publication.issued else {
            return true;
        };
        let mut focused = self.nodes.iter().filter(|n| n.focused);
        let Some(n) = focused.next() else {
            return false;
        };
        n.edit
            && focused.next().is_none()
            && issued
                .get(&n.id)
                .is_some_and(|entry| entry.focused && entry.matches(n))
    }

    pub(crate) fn published(&self, id: &str) -> bool {
        // The host can inspect its own scene before a provider request.
        self.publication.issued.as_ref().is_none_or(|issued| {
            self.node(id)
                .is_some_and(|n| issued.get(&n.id).is_some_and(|e| e.matches(n)))
        })
    }
}
