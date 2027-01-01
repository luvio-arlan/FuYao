//! Freshness, identity and evidence checks for sampled desktop actions.
//! No additional ledger or executor. The caller owns the single ordered state.
use super::{Core, Pending, desktop_target};
use fuyaprotocol::{
    ActionIntent, ActionStatus, CorrId, EffectSignal, InstrRev, MonoMs, Observation, SceneAnchor,
    SceneBinding, TargetKind,
};

pub(super) fn required(i: &ActionIntent) -> bool {
    desktop_target(i)
        || matches!(
            i.verb.as_str(),
            "click" | "type" | "press_key" | "invoke_menu" | "scroll" | "arrange_window"
        )
}

fn pins_focus(i: &ActionIntent) -> bool {
    let explicit = i
        .target
        .as_ref()
        .is_some_and(|t| t.kind == TargetKind::Element);
    !explicit || i.verb == "press_key"
}

fn valid(a: &SceneAnchor) -> bool {
    a.sample.valid()
        && (1..=128).contains(&a.object_id.len())
        && a.object_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

pub(super) fn same(old: &SceneAnchor, next: &SceneAnchor, focus: bool) -> bool {
    valid(old)
        && valid(next)
        && next.sample.follows(&old.sample)
        && old.object_id == next.object_id
        && old.sample.instance == next.sample.instance
        && old.sample.window_id == next.sample.window_id
        && old.sample.mask_rev == next.sample.mask_rev
        && (!focus || old.sample.focus_epoch == next.sample.focus_epoch)
}

fn describes(anchor: &SceneAnchor, obs: &Observation) -> bool {
    !obs.app_id.is_empty()
        && obs.app_id != "unknown"
        && obs.captured_at == anchor.sample.captured_at
        && obs.window_id == anchor.sample.window_id
        && obs.focus_epoch == anchor.sample.focus_epoch
}

pub(super) fn can_bind(
    i: &ActionIntent,
    b: &SceneBinding,
    o: &Observation,
    now: MonoMs,
    max_age: MonoMs,
) -> bool {
    required(i)
        && i.target
            .as_ref()
            .is_some_and(|t| t.app_id.as_ref() == Some(&o.app_id))
        && o.seq == i.basis.obs_seq
        && o.seq > 0
        && describes(&b.live, o)
        && same(&b.source, &b.live, pins_focus(i))
        && now
            .checked_sub(o.captured_at)
            .is_some_and(|age| age <= max_age)
}

impl Core {
    pub(super) fn on_scene_proposal(
        &mut self,
        task: &str,
        intent: ActionIntent,
        o: Observation,
        b: Box<SceneBinding>,
        ts: MonoMs,
    ) -> Result<(), String> {
        self.guard_task(task)?;
        if self.state.epoch == 0 || intent.task_id != task || !required(&intent) {
            return Err("unsupported scene proposal".into());
        }
        if self.state.actions.contains_key(&intent.id) {
            return Ok(());
        }
        let valid = !self.state.cancelled
            && intent.instr_rev == self.state.instr_rev
            && intent.instr_rev == intent.basis.instr_rev
            && self
                .state
                .latest_obs
                .as_ref()
                .is_none_or(|old| o.seq > old.seq)
            && b.live.sample.frame_id > self.state.last_frame
            && can_bind(&intent, &b, &o, ts, self.freshness_ms);
        if valid {
            self.retract_queued(fuyaprotocol::ReasonCode::StaleObservation);
            self.state.last_frame = b.live.sample.frame_id;
            self.state.latest_obs = Some(o);
        }
        self.on_proposal(task, intent, Some(ts), valid.then_some(b))
    }

    pub(super) fn on_scene_effect(
        &mut self,
        task: &str,
        corr: CorrId,
        rev: InstrRev,
        a: &SceneAnchor,
        s: EffectSignal,
    ) -> Result<(), String> {
        self.guard_task(task)?;
        let matches = self
            .state
            .actions
            .get(&s.action_id)
            .is_some_and(|p| p.corresponds(corr, rev, a, &s));
        if !matches {
            self.state.late_events_dropped = self.state.late_events_dropped.saturating_add(1);
            return Ok(());
        }
        // A revision may have happened since issue. Settle only the original pending action.
        self.on_effect(task, s, true)
    }
}

impl Pending {
    /// Confirmation cannot move a device action to a new target. Replace only
    /// the live proof of the original payload, leaving the source immutable.
    pub(super) fn refresh_approval(
        &mut self,
        refresh: Option<(Box<SceneAnchor>, Box<Observation>)>,
        latest: &mut Option<Observation>,
        last_frame: &mut u64,
        ts: MonoMs,
        max_age: MonoMs,
    ) -> bool {
        let Some(b) = self.binding.as_mut() else {
            return refresh.is_none();
        };
        let Some((live, o)) = refresh else {
            return false;
        };
        if !same(&b.live, &live, true)
            || live.sample.frame_id <= *last_frame
            || latest
                .as_ref()
                .is_none_or(|prev| prev.seq != self.intent.basis.obs_seq || o.seq <= prev.seq)
            || !describes(&live, &o)
            || ts
                .checked_sub(o.captured_at)
                .is_none_or(|age| age > max_age)
        {
            return false;
        }
        *last_frame = live.sample.frame_id;
        self.intent.basis.obs_seq = o.seq;
        b.live = *live;
        *latest = Some(*o);
        true
    }

    fn corresponds(&self, corr: CorrId, rev: InstrRev, a: &SceneAnchor, s: &EffectSignal) -> bool {
        let (Some(p), Some(o), Some(accepted)) = (&self.permit, &s.observed, self.accepted_at)
        else {
            return false;
        };
        self.record.status == ActionStatus::Dispatched
            && self.corr_id == Some(corr)
            && self.intent.instr_rev == rev
            && p.corr_id == corr
            && p.instr_rev == rev
            && p.anchor.as_ref().is_some_and(|old| same(old, a, false))
            && describes(a, o)
            && accepted <= o.captured_at
            && o.captured_at <= s.ts
            && s.ts <= p.expires_at
    }
}
