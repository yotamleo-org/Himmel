package route

import "encoding/json"

// on runs fn on the row of id after the sweep. An unknown id refuses.
func (e *Engine) on(op, id string, fn func(tx Tx, head, now int64, row Row) (Result, error)) (Result, error) {
	return e.run(true, op, id, func(tx Tx, head int64) (Result, error) {
		now := e.Now().Unix()
		if err := e.sweep(tx, now); err != nil {
			return Result{}, err
		}
		row, ok, err := tx.Get(id)
		if err != nil || !ok {
			return Result{Verdict: "UNKNOWN-DISPATCH"}, err
		}
		return fn(tx, head, now, row)
	})
}

// state is the read-only answer: nothing changed.
func state(row Row) (Result, error) { return Result{Verdict: row.State, State: row.State}, nil }

func notOwner() (Result, error) { return Result{Verdict: "NOT-OWNER"}, nil }

func cancel(tx Tx, row Row, reason string) error {
	row.State, row.Reason = "cancelled", reason
	if err := tx.Release(row.ID, "cancelled"); err != nil {
		return err
	}
	return tx.Put(row)
}

// stepAt finds the enabled step a binding names, in the chain resolved now.
func stepAt(c Chain, b binding) (Step, bool) {
	for _, s := range c.Steps {
		if c.Ref == b.PolicyRef && s.Position == b.Position && s.Enabled {
			return s, true
		}
	}
	return Step{}, false
}

// bound decodes raw only when it is the bytes admit issued, for this request.
func bound(row Row, q Request, owner Proc, raw []byte) (binding, bool) {
	var b binding
	ok := sum(raw) == row.BindingSHA && json.Unmarshal(raw, &b) == nil &&
		b.Fingerprint == q.fingerprint() && b.Owner == owner
	return b, ok
}

// Handoff is the only spawn permission. It repeats every filter on the
// original request and reads the credential fresh.
func (e *Engine) Handoff(id string, owner Proc, q Request, raw []byte) (Result, error) {
	return e.on("handoff", id, func(tx Tx, head, now int64, row Row) (Result, error) {
		if row.Owner != owner {
			return notOwner()
		}
		replay := row.State == "handed_off" && sum(raw) == row.BindingSHA
		switch {
		case replay || row.State == "admitted":
		case row.State == "handed_off" || row.State == "running" || row.State == "overlong":
			return Result{Verdict: "ALREADY-HANDED-OFF", State: row.State}, nil
		default:
			return state(row)
		}
		// A refused replay is read-only: an earlier grant may have been used.
		deny := func(reason string) (Result, error) {
			r := Result{Verdict: reason, Reason: reason, State: row.State}
			if replay {
				return r, nil
			}
			r.State = "cancelled"
			return r, cancel(tx, row, reason)
		}
		if len(raw) == 0 {
			return deny("binding_unavailable")
		}
		b, ok := bound(row, q, owner, raw)
		if !ok || b.Home != q.Home {
			return deny("binding_mismatch")
		}
		if head != b.Head {
			return deny("policy_changed")
		}
		role, chain, code, err := e.resolve(tx, q)
		if err != nil {
			return Result{}, err
		}
		s, found := stepAt(chain, b)
		if code != "" || !found || e.filter(q, role, chain, s) != "" || (Target{s.Provider, s.Access, s.Model, s.Depth}) != b.Target {
			return deny("receipt_mismatch")
		}
		a, skip, err := e.account(tx, s, now)
		if err != nil {
			return Result{}, err
		}
		if skip != "" || a.ID != b.AccountID || a.Key != b.AccountKey || !e.proven(a, s, q.Home) {
			return deny("identity_mismatch")
		}
		if !replay {
			row.State, row.HandedOff = "handed_off", now
			if err := tx.Put(row); err != nil {
				return Result{}, err
			}
		}
		return Result{Verdict: row.Verdict, State: row.State, Replayed: replay, Target: b.Target}, nil
	})
}

// Abort releases an attempt that certainly has no session.
func (e *Engine) Abort(id string, owner Proc, reason string, fleetRefused bool) (Result, error) {
	return e.on("abort", id, func(tx Tx, _, _ int64, row Row) (Result, error) {
		if row.Owner != owner {
			return notOwner()
		}
		ok := false
		switch reason {
		case "binding_unavailable":
			ok = row.State == "admitted"
		case "fleet_commit_refused", "target_unlaunchable", "spawn_failed":
			ok = fleetRefused && (row.State == "admitted" || row.State == "handed_off")
		}
		if !ok {
			return state(row)
		}
		return Result{Verdict: "cancelled", Reason: reason, State: "cancelled"}, cancel(tx, row, reason)
	})
}

// Started binds the live session; the owner stays as its supervisor.
func (e *Engine) Started(id string, owner, session Proc) (Result, error) {
	return e.on("started", id, func(tx Tx, _, _ int64, row Row) (Result, error) {
		if row.Owner != owner {
			return notOwner()
		}
		if row.State != "handed_off" || !e.Procs.Alive(session) {
			return state(row)
		}
		row.State, row.Session = "running", session
		r, _ := state(row)
		return r, tx.Put(row)
	})
}

// Refused records a provider refusal of a finished session. Only the verdict
// "provider_refused" is definitive enough for one automatic retry. Holds stay.
func (e *Engine) Refused(id string, owner Proc, sessionExited, prework bool) (Result, error) {
	var row Row
	var found bool
	if err := e.Store.Read(func(tx Tx) (err error) {
		row, found, err = tx.Get(id)
		return err
	}); err != nil {
		found = false
	}
	condition := ""
	if found {
		// The probe runs outside the lock; a failed probe is no fact.
		if c, err := e.Quota.Condition(row); err == nil {
			condition = c
		}
	}
	return e.on("refused", id, func(tx Tx, _, now int64, row Row) (Result, error) {
		if row.Owner != owner {
			return notOwner()
		}
		// The sweep may already have ended the row, with no reason yet.
		open := row.State == "running" || row.State == "handed_off" || row.State == "ended" && now-row.Ended < table.Seconds.Handoff
		if !open || row.Reported || !sessionExited || row.Session != (Proc{}) && e.Procs.Alive(row.Session) {
			return state(row)
		}
		row.Reported = true
		verdict := "account_refusal_ambiguous"
		if condition != "" && prework {
			verdict, row.Reason = "provider_refused", condition
			row.State, row.Ended = "ended", now
		} else {
			if condition != "" && row.State != "handed_off" {
				row.Reason = verdict
			}
			if row.State == "running" {
				row.State, row.Ended = "ended", now
			}
		}
		return Result{Verdict: verdict, Reason: row.Reason, State: row.State}, tx.Put(row)
	})
}

// Sweep moves rows forward only; a second run at the same time changes nothing.
func (e *Engine) Sweep() error {
	_, err := e.run(true, "sweep", "", func(tx Tx, _ int64) (Result, error) {
		return Result{}, e.sweep(tx, e.Now().Unix())
	})
	return err
}

func (e *Engine) sweep(tx Tx, now int64) error {
	rows, err := tx.Open()
	if err != nil {
		return err
	}
	for _, row := range rows {
		switch {
		case row.State == "admitted" && (!e.Procs.Alive(row.Owner) || now >= min(row.Created+table.Seconds.Handoff, row.Expires)):
			reason := "handoff_lapsed"
			if !e.Procs.Alive(row.Owner) {
				reason = "owner_gone"
			}
			err = cancel(tx, row, reason)
		case (row.State == "running" || row.State == "overlong") && !e.Procs.Alive(row.Session):
			row.State, row.Ended = "ended", now
			err = tx.Put(row)
		case row.State == "delegated" && row.Outcome == "":
			err = e.recover(tx, row, now)
		}
		if err != nil {
			return err
		}
	}
	if err := e.Quota.Settle(tx, now); err != nil {
		return err
	}
	if rows, err = tx.Open(); err != nil {
		return err
	}
	for _, row := range rows {
		if row.Expires == 0 || now < row.Expires {
			continue
		}
		reason := ""
		switch {
		case row.State == "running" && row.OpenHolds > 0:
			row.State, reason = "overlong", "overlong"
		case row.State == "handed_off", row.State == "ended" && row.OpenHolds > 0:
			row.State, reason = "expired", "expired"
		default:
			continue
		}
		if err := tx.Release(row.ID, reason); err != nil {
			return err
		}
		if err := tx.Put(row); err != nil {
			return err
		}
	}
	return nil
}
