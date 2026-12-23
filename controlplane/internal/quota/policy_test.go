// Promise: Exact-target checks cannot walk the fallback chain or authorize unresolved egress.
package quota

import (
	"context"
	"sync/atomic"
	"testing"
)

func TestResolver(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 8650)
	b := f.step
	b.Below = 90
	f.p.Chains[Scope{"*", "reviewer"}] = Chain{Steps: []Step{b}}
	eq(t, f.check().Token(), "SKIPPED-BANK")
	f.r.Kind = "review"
	eq(t, f.check().Token(), "PROCEED")
	f.p.Estimates[EstimateKey{"claude", FiveHour, "reviewer", "deep"}] = Estimate{CP: 400}
	eq(t, f.check().Token(), "SKIPPED-BANK")
	f.r.Kind = "build"
	f.p.Chains[Scope{"himmel", "builder"}] = Chain{Steps: []Step{b}}
	eq(t, f.check().Verdict, Admit)
	f.r.Repo = "else"
	eq(t, f.check().Verdict, SkipBank)
	b.Depth = "fast"
	f.chain(f.step, b)
	eq(t, f.check().Reason, "target_ambiguous")
	f.r.Depth = "deep"
	eq(t, f.check().Verdict, SkipBank)
	f.step.Model = "unlisted"
	eq(t, f.check().Reason, "target_not_in_policy")
	f.r.Kind = "missing"
	eq(t, f.check().Reason, "role_unresolved")
	f.r.Kind = ""
	eq(t, f.check().Reason, "request_incomplete")
	eq(t, len(f.Jobs), 0)
}

func TestFallbackAndEgress(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 9000)
	b := f.step
	b.Provider = "openai-codex"
	b.Model = "gpt"
	b.Position = 2
	b.Bank = "codex"
	b.Windows = []Window{{Name: Weekly}}
	f.chain(f.step, b)
	eq(t, f.check().Token(), "SKIPPED-BANK")
	v := f.admit("a")
	eq(t, v.Verdict, Warn)
	eq(t, v.Target, b.Target)
	eq(t, len(v.Skipped), 1)
	eq(t, len(f.Jobs["a"].Holds), 0)
	eq(t, f.Jobs["a"].Expires, f.now+21600)
	f.r.Corpus = nil
	for _, policyOnly := range []bool{false, true} {
		eq(t, f.Check(f.r, b.Target, policyOnly).Reason, "corpus_unresolved")
		want := FiveHour
		if policyOnly {
			want = ""
		}
		eq(t, f.Check(f.r, f.step.Target, policyOnly).Reason, want)
	}
	f.r.Corpus = []string{"code", "private"}
	eq(t, f.admit("b").Reason, "egress")
	f.r.Corpus = []string{"code"}
	f.Health = nil
	eq(t, f.Check(f.r, b.Target, true).Token(), "NO-LAUNCH")
	eq(t, f.Check(f.r, b.Target, true).Verdict, Admit)
	eq(t, f.Check(f.r, b.Target, false).Reason, "identity_mismatch")
	f.p.FamilyOK = func(Request, Step) bool { return false }
	eq(t, f.admit("c").Reason, "same_family")
	f.p.Capable = func(Request, Step) bool { return false }
	eq(t, f.admit("d").Reason, "below_capability")
}

func TestPaths(t *testing.T) {
	f := setup()
	f.step.Access = "api_key"
	f.step.Path = Balance
	f.step.Bank = "openrouter"
	f.step.OnUnknown = "use"
	f.chain(f.step)
	eq(t, f.admit("unknown").Verdict, SkipBank)
	f.record(Credit, Reading{State: OK, Remaining: 2.99})
	eq(t, f.check().Verdict, SkipBank)
	f.record(Credit, Reading{State: OK, Remaining: 3})
	v := f.admit("credit")
	eq(t, v.Verdict, Admit)
	f.now += 61
	eq(t, f.Handoff("credit", f.owner, f.r, v.Binding).Token(), "NO-LAUNCH")
	f.step.Path = OpenAI
	f.chain(f.step)
	eq(t, f.check().Verdict, SkipBank)
	f.CreditOK["a"] = true
	f.grant(t, "api")
	eq(t, len(f.Jobs["api"].Holds), 0)
	f.step.Path = Cooldown
	f.step.Access = "sign_in"
	f.step.Bank = "grok"
	f.chain(f.step)
	eq(t, f.check().Verdict, SkipBank)
	f.step.Bank = "coderabbit"
	f.chain(f.step)
	eq(t, f.check().Verdict, Admit)
	f.record(Reactive, Reading{State: Cooling, Reset: f.now + 10})
	eq(t, f.check().Reason, "cooling")
	f.now += 10
	eq(t, f.check().Verdict, Admit)
	f.step.Path = ClaudeFloor
	f.r.Kind = "review"
	f.p.Chains[Scope{"*", "reviewer"}] = Chain{Steps: []Step{f.step}}
	eq(t, f.check().Verdict, Floor)
	eq(t, f.admit("floor").Reason, "claude_floor_not_managed")
}

func TestExhaustionAndLocks(t *testing.T) {
	f := setup()
	f.p.Verified = false
	eq(t, f.admit("a").Verdict, Locked)
	f.p.Verified = true
	f.busy = true
	eq(t, f.admit("a").Verdict, Busy)
	f.busy = false
	f.Platform = "darwin"
	eq(t, f.admit("a").Verdict, UnsupportedPlatform)
	eq(t, f.check().Verdict, Warn)
	eq(t, len(f.Jobs), 0)
	f.Platform = "linux"
	eq(t, f.admit("bad#1").Reason, "request_incomplete")
	f.step.Account = ""
	f.chain(f.step)
	eq(t, f.admit("a").Verdict, Unprovisioned)
	for _, v := range []Verdict{Wait, Ask} {
		f.p.Chains[Scope{"*", "builder"}] = Chain{Exhausted: v}
		eq(t, f.admit(string(v)).Verdict, v)
	}
	for _, v := range []Verdict{Refuse, Busy, Locked, Conflict, Delegate, Wait, Ask, UnsupportedPlatform, Unprovisioned, Floor, "BANK-UNKNOWN", ""} {
		eq(t, Decision{Verdict: v, Launch: true}.Token(), "NO-LAUNCH")
	}
	eq(t, Decision{Verdict: Admit}.Token(), "NO-LAUNCH")
	eq(t, Decision{Verdict: SkipFleet}.Token(), "SKIPPED-FLEET")
}

type probeFunc func(Meter) Answer

func (probe probeFunc) Read(m Meter) Answer { return probe(m) }
func TestSampler(t *testing.T) {
	f := setup()
	var calls int
	f.Sampler = &Sampler{Probe: probeFunc(func(m Meter) Answer {
		if !f.mu.TryLock() {
			t.Fatal("probe inside transaction")
		}
		f.mu.Unlock()
		calls++
		if calls == 1 {
			return Answer{Failed: true}
		}
		return Answer{Account: m.Account, Windows: map[string]Reading{FiveHour: Percentage("40", 100000)}}
	})}
	eq(t, f.admit("a").Verdict, Warn)
	f.now += 299
	eq(t, f.admit("b").Verdict, Warn)
	eq(t, calls, 1)
	f.now++
	eq(t, f.admit("c").Verdict, Admit)
	eq(t, calls, 2)
	f.now += 600
	f.admit("d")
	eq(t, calls, 2)
	f.now++
	f.admit("e")
	eq(t, calls, 3)
	f.Sample(f.step.Meter, true)
	eq(t, calls, 3)
	f.now += 3540
	f.Sample(f.step.Meter, true)
	eq(t, calls, 4)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	f.RunSweeper(ctx)
	f.RunSampler(ctx, f.step.Meter)
}

func TestSingleFlight(t *testing.T) {
	f := setup()
	waiting := make(chan bool)
	done := make(chan bool)
	var n atomic.Int32
	f.Sampler = &Sampler{Probe: probeFunc(func(Meter) Answer {
		if n.Add(1) == 1 {
			waiting <- true
			<-waiting
		}
		return Answer{Failed: true}
	})}
	go func() { f.Sample(f.step.Meter, false); done <- true }()
	<-waiting
	f.Sample(f.step.Meter, false)
	waiting <- true
	<-done
	eq(t, n.Load(), int32(1))
}

func TestTrace(t *testing.T) {
	f := setup()
	var events []string
	f.Emit = func(v Trace) bool {
		if !f.mu.TryLock() {
			t.Fatal("trace under lock")
		}
		f.mu.Unlock()
		events = append(events, v.Kind)
		return len(events) > 1
	}
	f.grant(t, "j")
	f.Sweep()
	eq(t, len(events), 3)
	eq(t, events[2], "handoff")
}

func TestRefusalAfterProbeSweep(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 5000)
	j := f.runJob(t, "id")
	f.now++
	f.alive[f.child] = false
	f.Sampler = &Sampler{Probe: probeFunc(func(m Meter) Answer {
		return Answer{Account: m.Account, Windows: map[string]Reading{Reactive: {State: Cooling}}}
	})}
	eq(t, f.Refused("id", f.owner, f.child, true, true).Retry, true)
	eq(t, j.Refusal, "rate_limited")
	eq(t, f.Refused("id", f.owner, f.child, true, true).Retry, false)
}

func TestSettleProbe(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 5000)
	j := f.runJob(t, "one")
	second := f.runJob(t, "two")
	calls := 0
	m := f.step.Meter
	f.Sampler = &Sampler{Probe: probeFunc(func(Meter) Answer {
		calls++
		return Answer{Account: m.Account, Windows: map[string]Reading{FiveHour: Percentage("50", 100000)}}
	})}
	last := f.sampleDue(m, 0)
	f.alive[f.child] = false
	f.Sweep()
	f.now += 89
	last = f.sampleDue(m, last)
	eq(t, calls, 1)
	f.now++
	last = f.sampleDue(m, last)
	eq(t, calls, 2)
	eq(t, j.Holds[0].Reason, "settled")
	eq(t, second.Holds[0].Reason, "settled")
	f.sampleDue(m, last)
	eq(t, calls, 2)
}

func TestOneAutomaticRetry(t *testing.T) {
	f := setup()
	b := f.step
	b.Position = 2
	b.Model = "other"
	b.Bank = "codex"
	b.Account = "b"
	b.Ref = "p/2/9"
	f.Health["b"] = f.Health["a"]
	f.chain(f.step, b)
	for _, id := range []string{"a", "b"} {
		f.alive[f.child] = true
		j := f.runJob(t, id)
		eq(t, j.Account, id)
		f.now++
		f.Record(j.Meter, Answer{Account: id, Health: &Health{State: "rate_limited"}})
		f.alive[f.child] = false
		eq(t, f.Refused(id, f.owner, f.child, true, true).Retry, id == "a")
	}
	eq(t, f.admit("c").Reason, "provider_refused")
}

func TestBadEstimatesAndFreshness(t *testing.T) {
	f := setup()
	f.sample(FiveHour, 8000)
	for _, est := range []Estimate{{CP: 9}, {CP: 5001}, {CP: 10, MaxJob: 299}, {CP: 10, MaxJob: 86401}} {
		f.est(FiveHour, est.CP, est.MaxJob)
		eq(t, f.check().Reason, "estimate")
	}
	f.est(FiveHour, 10, 300)
	f.now += 600
	eq(t, f.check().Verdict, Admit)
	f.now++
	eq(t, f.check().Verdict, Warn)
	f.step.Bank = "antigravity-gemini"
	f.step.OnUnknown = "use"
	f.chain(f.step)
	eq(t, f.check().Verdict, SkipBank)
	f.sample(FiveHour, 8000)
	eq(t, f.check().Verdict, Admit)
	f.now += 61
	eq(t, f.check().Verdict, SkipBank)
}
