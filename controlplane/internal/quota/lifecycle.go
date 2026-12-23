package quota

import "crypto/sha256"

func (j *Job) release(reason string, now int64) {
	for i := range j.Holds {
		h := &j.Holds[i]
		if h.Reason == "" {
			h.Reason, h.Released = reason, now
		}
	}
}

func (j *Job) cancel(reason string, now int64) {
	j.Phase, j.Refusal = Cancelled, reason
	j.release("cancelled", now)
}

func (j *Job) status(reason string) Result {
	r := fail(reason)
	if j != nil {
		r.Phase = j.Phase
		r.Outcome = j.Outcome
	}
	return r
}

func (e *Engine) owned(j *Job, o Process) string {
	if j == nil {
		return "UNKNOWN-DISPATCH"
	}
	if !o.valid() || o != j.Owner || !e.Alive(o) {
		return "NOT-OWNER"
	}
	return ""
}

func (e *Engine) Handoff(id string, o Process, r Request, raw []byte) Result {
	return e.run(Write, true, func(p Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if why := e.owned(j, o); why != "" {
			return j.status(why)
		}
		replay := j.Phase == HandedOff
		if replay && j.Hash != sha256.Sum256(raw) || j.Phase == Running || j.Phase == Overlong {
			return j.status("ALREADY-HANDED-OFF")
		}
		if !replay && j.Phase != Admitted {
			return j.status(string(j.Phase))
		}
		step, why := e.verify(p, j, r, raw, false)
		if why == "" && (!e.proof(st, step, r, now) || step.Path == Balance && !st.balance(p, step, now)) {
			why = "identity_mismatch"
		}
		if why != "" {
			if !replay {
				j.cancel(why, now)
			}
			return j.status(why)
		}
		if !replay {
			j.Granted, j.Phase = now, HandedOff
		}
		return Result{Decision: Decision{Verdict: Admit, Target: step.Target, Launch: true}, Phase: j.Phase, Replayed: replay, Head: p.Head}
	})
}

func (e *Engine) Abort(id string, o Process, reason string, fleetRefused bool) Result {
	return e.run(Write, false, func(_ Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if why := e.owned(j, o); why != "" {
			return j.status(why)
		}
		switch reason {
		case "binding_unavailable":
			if j.Phase == Admitted {
				j.cancel(reason, now)
			}
		case "fleet_commit_refused", "target_unlaunchable", "spawn_failed":
			if fleetRefused && (j.Phase == Admitted || j.Phase == HandedOff) {
				j.cancel(reason, now)
			}
		}
		return j.status(string(j.Phase))
	})
}

func (e *Engine) Started(id string, o, session Process) Result {
	return e.run(Write, false, func(_ Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if why := e.owned(j, o); why != "" {
			return j.status(why)
		}
		if j.Phase != HandedOff || now >= j.Expires || !session.valid() || session == o || !e.Alive(session) {
			return j.status("session_unconfirmed")
		}
		j.Phase, j.Session = Running, session
		return j.status("running")
	})
}

// Event is the adapter's classification of one structured CLI event. An absent
// adapter, wrapper, parse error or work before the terminal error fails closed.
type Event string

func Prework(direct bool, events []Event) bool {
	if !direct || len(events) == 0 {
		return false
	}
	for _, v := range events[:len(events)-1] {
		if v != "progress" {
			return false
		}
	}
	switch events[len(events)-1] {
	case "rate_limited", "credential_rejected", "credit_below_floor":
		return true
	}
	return false
}

// Refused consumes the account probe independently of the supervisor's evidence.
// The supervisor passes the actual exited child for the pre-start case.
func (e *Engine) Refused(id string, o, child Process, exited, evidence bool) Result {
	if e.Sampler != nil && exited && child.valid() && !e.Alive(child) {
		e.refreshJob(id, o, child)
	}
	return e.run(Write, false, func(p Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if why := e.owned(j, o); why != "" {
			return j.status(why)
		}
		// A probe or the timer can sweep the dead session before this report.
		confirmed := (j.Phase == Running || j.Phase == Ended) && j.Session == child
		if !exited || !child.valid() || e.Alive(child) || j.RefusalReported || j.Phase != HandedOff && !confirmed {
			return j.status("unconfirmed_exit")
		}
		reason := st.condition(p, j, now)
		definite := reason != "" && evidence
		if !definite && j.Phase == HandedOff {
			return j.status("ambiguous")
		}
		if reason != "" && !definite {
			reason = "account_refusal_ambiguous"
		}
		if j.Phase != Ended {
			j.Phase, j.EndedAt = Ended, now
		}
		j.Refusal, j.RefusalReported = reason, true
		result := j.status(reason)
		result.Retry = definite
		for _, prev := range st.Jobs {
			if prev != j && prev.Group == j.Group && prev.definitive() && now-prev.Created < retrySeconds {
				result.Retry = false
			}
		}
		return result
	})
}

func (j *Job) definitive() bool {
	switch j.Refusal {
	case "rate_limited", "credential_rejected", "credit_below_floor":
		return true
	}
	return false
}

func (st *State) condition(p Policy, j *Job, now int64) string {
	h := st.Health[j.Account]
	if h.Checked > j.Granted && h.Checked <= now && h.State == "rejected" {
		return "credential_rejected"
	}
	cd := st.Readings[j.key(Reactive)]
	if cd.Observed > j.Granted && cd.Observed <= now && cd.State == Cooling {
		return "rate_limited"
	}
	k := j.key(Credit)
	if b := st.Readings[k]; j.Path == Balance && b.Observed > j.Granted && b.Observed <= now && b.State == OK && b.Remaining < *p.limits(k).Floor {
		return "credit_below_floor"
	}
	return ""
}

func (st *State) memory(group string, s Step, now int64) string {
	var latest *Job
	var why string
	for _, j := range st.Jobs {
		if j.Group != group || j.Position != s.Position || now-j.Created >= retrySeconds || latest != nil && latest.Ordinal > j.Ordinal {
			continue
		}
		if j.definitive() || j.Refusal == "account_refusal_ambiguous" {
			return "provider_refused"
		}
		if s.Path != API7069 || j.DelegateAccount != s.DelegateAccount {
			continue
		}
		switch j.Outcome {
		case Dry:
			why = "api_account_dry"
		case Lost:
			why = "api_delegation_lost"
		case BadShape:
			why = "delegate_shape"
		default:
			continue
		}
		latest = j
	}
	return why
}
