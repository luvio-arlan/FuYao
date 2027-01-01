//! A v3 dispatch is an offer. claimControl consumes it synchronously. A
//! successful submit is the grant, never a new command waiting to be polled.
use super::{Core, Pending, scene};
use fuyaprotocol::{
    ActionStatus, ControlPermit, CoreCommand, DispatchMode, MonoMs, Target, TargetKind,
};

impl Pending {
    pub(super) fn command(&self, corr_id: u64) -> CoreCommand {
        let i = &self.intent;
        CoreCommand::Dispatch {
            action_id: i.id.clone(),
            verb: i.verb.clone(),
            bound_target: i.target.clone().unwrap_or(Target {
                kind: TargetKind::App,
                r#ref: None,
                label: None,
                role: None,
                app_id: None,
                point: None,
            }),
            params: i.params.clone(),
            corr_id,
            mode: DispatchMode::Background,
            expected_effect: i.expected_effect.clone(),
        }
    }

    pub(super) fn unclaimed(&self) -> bool {
        self.record.status == ActionStatus::Dispatched
            && self.permit.is_some()
            && self.claimed_at.is_none()
    }
}

impl Core {
    pub(super) fn claim_control(
        &mut self,
        task: &str,
        permit: &ControlPermit,
        payload: &CoreCommand,
        ts: MonoMs,
    ) -> Result<(), String> {
        self.guard_task(task)?;
        let s = &mut self.state;
        let p = s
            .actions
            .get_mut(&permit.action_id)
            .ok_or("unknown action")?;
        if !self.outbox.is_empty()
            || s.cancelled || s.closed || !s.revoked.is_empty()
            || s.epoch == 0 || s.epoch != permit.epoch || task != permit.task_id
            || s.instr_rev != permit.instr_rev || p.corr_id != Some(permit.corr_id)
            || !p.unclaimed() || p.receipted || p.permit.as_deref() != Some(permit)
            || ts < permit.issued_at || ts >= permit.expires_at
            || p.binding.as_ref().is_some_and(|b| {
                s.latest_obs.as_ref().is_none_or(|o| !scene::can_bind(&p.intent,b,o,ts,self.freshness_ms))
            })
            // Equality covers exact parameters, target and evidence predicate.
            // The short payload digest alone is never proof of their equality.
            || p.command(permit.corr_id) != *payload
        {
            s.late_events_dropped = s.late_events_dropped.saturating_add(1);
            return Err("control grant unavailable".into());
        }
        p.claimed_at = Some(ts);
        Ok(())
    }
}
