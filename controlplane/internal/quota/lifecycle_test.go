// Promise: Only the bound owner can consume a grant, and ambiguous spawns keep coverage.
package quota

import "testing"

func TestReceiptAndHandoff(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 7000)
	r := f.admit("a")
	j := f.Jobs["a"]
	replay := f.admit("a")
	eq(t, replay.Replayed, true)
	eq(t, len(replay.Binding), 0)
	eq(t, replay.Head, int64(7))
	other := f.r
	other.Home = "/fixture/b"
	eq(t, f.Admit("a", f.owner, other).Verdict, Conflict)
	eq(t, f.Handoff("bad", f.owner, f.r, r.Binding).Reason, "UNKNOWN-DISPATCH")
	eq(t, f.Handoff("a", f.child, f.r, r.Binding).Reason, "NOT-OWNER")
	eq(t, f.Abort("a", Process{1, 2}, "binding_unavailable", false).Phase, Admitted)
	j.Position = 2
	j.Decision.Target.Model = "forged"
	grant := f.Handoff("a", f.owner, f.r, r.Binding)
	eq(t, grant.Target, f.step.Target)
	eq(t, grant.Replayed, false)
	eq(t, f.Handoff("a", f.owner, f.r, r.Binding).Replayed, true)
	eq(t, f.Handoff("a", f.owner, f.r, nil).Reason, "ALREADY-HANDED-OFF")
	eq(t, f.Handoff("a", f.owner, other, r.Binding).Reason, "binding_mismatch")
	f.Proof = func(Step, string) bool { return false }
	eq(t, f.Handoff("a", f.owner, f.r, r.Binding).Reason, "identity_mismatch")
	f.p.Head++
	eq(t, f.Handoff("a", f.owner, f.r, r.Binding).Reason, "policy_changed")
	eq(t, f.admit("a").Token(), "NO-LAUNCH")
	eq(t, f.admit("a").Head, int64(7))
	eq(t, f.Abort("a", f.owner, "spawn_failed", false).Phase, HandedOff)
	eq(t, f.Abort("a", f.owner, "binding_unavailable", true).Phase, HandedOff)
	eq(t, f.Started("a", f.owner, Process{2, 3}).Phase, HandedOff)
	eq(t, j.Holds[0].Reason, "")
	eq(t, f.Abort("a", f.owner, "fleet_commit_refused", true).Phase, Cancelled)
	eq(t, j.Holds[0].Reason, "cancelled")
}

func TestGrantFailures(t *testing.T) {
	for _, why := range []string{"binding_unavailable", "binding_mismatch", "identity_mismatch", "policy_changed", "receipt_mismatch"} {
		t.Run(why, func(t *testing.T) {
			f := setup()
			f.sample(FiveHour, 6000)
			raw := f.admit("x").Binding
			switch why {
			case "binding_unavailable":
				raw = nil
			case "binding_mismatch":
				raw[0] = 'x'
			case "identity_mismatch":
				f.Health["a"] = Health{"ok", "other", f.now}
			case "policy_changed":
				f.p.Head++
			case "receipt_mismatch":
				f.step.Model = "substitute"
				f.chain(f.step)
			}
			eq(t, f.Handoff("x", f.owner, f.r, raw).Reason, why)
			eq(t, f.Jobs["x"].Phase, Cancelled)
			eq(t, f.Jobs["x"].Holds[0].Reason, "cancelled")
		})
	}
}

func TestSweepOwnersAndDeadlines(t *testing.T) {
	f := setup()
	f.est(FiveHour, 100, 300)
	f.sample(FiveHour, 6000)
	f.admit("a")
	f.now += 299
	f.Sweep()
	eq(t, f.Jobs["a"].Phase, Admitted)
	f.now++
	f.Sweep()
	f.Sweep()
	eq(t, f.Jobs["a"].Phase, Cancelled)
	f.est(FiveHour, 100, 21600)
	f.admit("late")
	f.now += 600
	f.Sweep()
	eq(t, f.Jobs["late"].Phase, Cancelled)
	f.sample(FiveHour, 6000)
	f.admit("pending")
	f.grant(t, "ambiguous")
	f.alive[f.owner] = false
	f.alive[Process{1, 2}] = true
	f.Sweep()
	eq(t, f.Jobs["pending"].Phase, Cancelled)
	j := f.Jobs["ambiguous"]
	f.now = j.Expires - 1
	f.Sweep()
	eq(t, j.Phase, HandedOff)
	f.now++
	f.Sweep()
	eq(t, j.Phase, Expired)
	eq(t, j.Holds[0].Reason, "expired")
	eq(t, j.Doctor, "quota.reservation-expired")
	f.now += 7 * 86400
	f.Sweep()
	eq(t, len(f.Jobs), 0)
	eq(t, len(f.Recent[f.step.key(FiveHour)]), 0)
}

func TestLifetimeAndReset(t *testing.T) {
	f := setup()
	f.step.Windows = append(f.step.Windows, Window{Name: Weekly})
	f.chain(f.step)
	f.est(FiveHour, 100, 300)
	f.sample(FiveHour, 6000)
	j := f.runJob(t, "a")
	eq(t, len(j.Holds), 1)
	eq(t, j.Expires, f.now+21600)
	eq(t, j.Holds[0].Expires, j.Expires)
	f.sample(Weekly, 5000)
	k := f.runJob(t, "b")
	eq(t, len(k.Holds), 2)
	eq(t, k.Holds[0].Expires, k.Holds[1].Expires)
	f.alive[f.owner] = false
	f.now += 300
	for _, w := range []string{FiveHour, Weekly} {
		f.record(w, Reading{State: OK, Reset: 110000, UsedCP: 100})
	}
	for _, h := range k.Holds {
		eq(t, h.Epoch, int64(110000))
		eq(t, h.Reason, "")
	}
	f.now = k.Expires
	f.Sweep()
	f.Sweep()
	eq(t, k.Phase, Overlong)
	eq(t, k.Doctor, "quota.reservation-overlong")
	eq(t, f.admit("b").Token(), "NO-LAUNCH")
	for _, h := range k.Holds {
		eq(t, h.Reason, "overlong")
	}
	f.alive[f.child] = false
	f.Sweep()
	f.Sweep()
	eq(t, k.Phase, Ended)
}

func TestSettling(t *testing.T) {
	for _, mode := range []string{"settled", "reset", "expired"} {
		f := setup()
		f.sample(FiveHour, 5000)
		j := f.runJob(t, "a")
		f.alive[f.child] = false
		f.Sweep()
		eq(t, j.Phase, Ended)
		f.now += 89
		f.sample(FiveHour, 5500)
		eq(t, j.Holds[0].Reason, "")
		switch mode {
		case "settled":
			f.now++
			f.sample(FiveHour, 5600)
		case "reset":
			f.record(FiveHour, Reading{State: OK, Reset: 110000})
		case "expired":
			f.now = j.Expires
			f.Sweep()
		}
		f.Sweep()
		eq(t, j.Holds[0].Reason, mode)
	}
}

func TestPrework(t *testing.T) {
	for _, events := range [][]Event{nil, {"turn", "rate_limited"}, {"tool", "rate_limited"}, {"parse_error", "rate_limited"}, {"progress"}, {"other"}} {
		eq(t, Prework(true, events), false)
	}
	eq(t, Prework(false, []Event{"rate_limited"}), false)
	eq(t, Prework(true, []Event{"progress", "rate_limited"}), true)
}

func TestRefusal(t *testing.T) {
	for _, started := range []bool{false, true} {
		for _, evidence := range []bool{false, true} {
			f := setup()
			f.step.RequireNoCooldown = false
			f.chain(f.step)
			f.sample(FiveHour, 4000)
			f.grant(t, "a")
			if started {
				f.Started("a", f.owner, f.child)
			}
			j := f.Jobs["a"]
			eq(t, f.Refused("a", f.owner, f.child, true, true).Reason, "unconfirmed_exit")
			f.now++
			f.record(Reactive, Reading{State: Cooling})
			f.alive[f.child] = false
			eq(t, f.Refused("a", Process{1, 2}, f.child, true, true).Reason, "NOT-OWNER")
			v := f.Refused("a", f.owner, f.child, true, evidence)
			eq(t, v.Retry, evidence)
			eq(t, j.Holds[0].Reason, "")
			eq(t, f.Readings[f.step.key(Reactive)].CooldownUntil, f.now+900)
			if evidence || started {
				eq(t, j.Phase, Ended)
				if evidence {
					eq(t, j.Refusal, "rate_limited")
				} else {
					eq(t, j.Refusal, "account_refusal_ambiguous")
				}
				eq(t, f.admit("b").Reason, "provider_refused")
			} else {
				eq(t, j.Phase, HandedOff)
			}
		}
	}
}

func TestRefusalWithoutReset(t *testing.T) {
	for _, reason := range []string{"credential_rejected", "credit_below_floor", ""} {
		f := setup()
		if reason == "credit_below_floor" {
			f.step.Path = Balance
			f.step.Access = "api_key"
			f.step.Bank = "openrouter"
			f.chain(f.step)
			f.record(Credit, Reading{State: OK, Remaining: 4})
		}
		j := f.runJob(t, "job")
		f.now++
		switch reason {
		case "credential_rejected":
			f.Health["a"] = Health{State: "rejected", Checked: f.now}
		case "credit_below_floor":
			f.record(Credit, Reading{State: OK, Remaining: 2})
		}
		f.alive[f.child] = false
		v := f.Refused("job", f.owner, f.child, true, true)
		eq(t, v.Retry, reason != "")
		eq(t, j.Refusal, reason)
		eq(t, j.Phase, Ended)
		eq(t, f.Readings[f.step.key(Reactive)].CooldownUntil, int64(0))
	}
}

func TestOwnerAbortAndReplay(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 7000)
	eq(t, f.admit("a").Token(), "PROCEED")
	eq(t, f.Abort("a", f.owner, "binding_unavailable", false).Phase, Cancelled)
	eq(t, f.reserved(f.step.key(FiveHour)), 0)
	eq(t, f.admit("a").Token(), "NO-LAUNCH")
	f.grant(t, "b")
	eq(t, f.Abort("b", f.owner, "unknown", true).Phase, HandedOff)
	eq(t, f.Abort("b", f.owner, "target_unlaunchable", true).Phase, Cancelled)
	eq(t, f.reserved(f.step.key(FiveHour)), 0)
}

func TestHandoffRace(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 7000)
	b := f.admit("id").Binding
	results := make(chan Result, 10)
	for i := range 10 {
		go func() {
			owner := f.owner
			if i%2 == 1 {
				owner = f.child
			}
			results <- f.Handoff("id", owner, f.r, b)
		}()
	}
	wins, replays, foreign := 0, 0, 0
	for range 10 {
		r := <-results
		switch {
		case r.Reason == "NOT-OWNER":
			foreign++
		case r.Launch && r.Replayed:
			replays++
		case r.Launch:
			wins++
		}
	}
	eq(t, wins, 1)
	eq(t, replays, 4)
	eq(t, foreign, 5)
	eq(t, f.reserved(f.step.key(FiveHour)), 200)
}

func TestZeroHolds(t *testing.T) {
	f := setup()
	j := f.runJob(t, "id")
	eq(t, len(j.Holds), 0)
	f.now = j.Expires
	f.Sweep()
	eq(t, j.Phase, Overlong)
	f.alive[f.child] = false
	f.Sweep()
	eq(t, j.Phase, Ended)
}
