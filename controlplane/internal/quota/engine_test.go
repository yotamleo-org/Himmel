// Promise: No second caller can consume reserved capacity or borrow a different target's approval.
package quota

import (
	"errors"
	"fmt"
	"sync"
	"testing"
)

type fixture struct {
	*Engine
	*State
	mu           sync.Mutex
	p            Policy
	now          int64
	busy         bool
	alive        map[Process]bool
	step         Step
	r            Request
	owner, child Process
}

func (f *fixture) Transaction(mode Mode, fn func(Policy, *State)) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.busy {
		return errors.New("busy")
	}
	if mode == PolicyOnly {
		fn(f.p, nil)
	} else {
		fn(f.p, f.State)
	}
	return nil
}

func setup() *fixture {
	f := &fixture{State: NewState(), now: 10000, owner: Process{1, 1}, child: Process{2, 2}}
	f.alive = map[Process]bool{f.owner: true, f.child: true}
	f.Engine = &Engine{Store: f, Now: func() int64 { return f.now }, Alive: func(o Process) bool { return f.alive[o] }, Platform: "linux", Proof: func(s Step, h string) bool { return h == "/fixture/a" }}
	f.r = Request{Repo: "himmel", Kind: "build", Home: "/fixture/a", Corpus: []string{"code"}, Profile: "worker-impl", D7Eligible: true}
	f.step = Step{Target: Target{"claude-tier", "sign_in", "sonnet", "deep"}, Meter: Meter{"a", "claude"}, Path: Subscription, Ref: "p/1/9", Position: 1, Enabled: true, ProviderEnabled: true, Active: true, AccountKey: "login", Windows: []Window{{Name: FiveHour}}, Below: 85, RequireNoCooldown: true}
	yes := func(Request, Step) bool { return true }
	f.p = Policy{Verified: true, Head: 7, Roles: map[string]string{"build": "builder", "review": "reviewer"}, Derived: map[string]Chain{}, Chains: map[Scope]Chain{}, Capable: yes, FamilyOK: yes, Classes: []string{"code", "private"}, Egress: func(c, p string) string {
		if c == "code" {
			return "allow+log"
		}
		return "deny"
	}, Windows: map[Key]Limits{}, Caps: map[string]int{}, WeeklyLifts: map[string]Lift{}, Estimates: map[EstimateKey]Estimate{}}
	f.Health["a"] = Health{"ok", "login", f.now}
	f.chain(f.step)
	return f
}

func (f *fixture) chain(steps ...Step) { f.p.Chains[Scope{"*", "builder"}] = Chain{Steps: steps} }
func (f *fixture) sample(w string, cp int) {
	f.record(w, Reading{State: OK, UsedCP: cp, Reset: 100000})
}

func (f *fixture) record(w string, r Reading) {
	f.Record(f.step.Meter, Answer{Account: f.step.Account, Windows: map[string]Reading{w: r}})
}

func (f *fixture) est(w string, cp int, d int64) {
	f.p.Estimates[EstimateKey{f.step.Bank, w, "builder", "deep"}] = Estimate{cp, d, 9}
}

func (f *fixture) admit(id string) Result { return f.Admit(id, f.owner, f.r) }
func (f *fixture) check() Result          { return f.Check(f.r, f.step.Target, false) }
func eq[T comparable](t *testing.T, got, want T) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func (f *fixture) grant(t *testing.T, id string) Result {
	t.Helper()
	v := f.admit(id)
	eq(t, v.Token(), "PROCEED")
	eq(t, f.Handoff(id, f.owner, f.r, v.Binding).Phase, HandedOff)
	return v
}

func (f *fixture) runJob(t *testing.T, id string) *Job {
	t.Helper()
	f.grant(t, id)
	eq(t, f.Started(id, f.owner, f.child).Phase, Running)
	return f.Jobs[id]
}

func TestDecimal(t *testing.T) {
	for s, want := range map[string]int{"80.01": 8001, "84.999": 8500, "99.999999999": 10000, "0.000001": 1, "1e2": 10000, "0": 0} {
		r := Percentage(s, 100000)
		eq(t, r.State, OK)
		eq(t, r.UsedCP, want)
	}
	for _, s := range []string{"NaN", "Inf", "1/2", "100.0001", "-1", "bad", "", "0x1", "1_0"} {
		eq(t, Percentage(s, 100000).Reason, "malformed")
	}
	f := setup()
	f.est(FiveHour, 499, 300)
	f.record(FiveHour, Percentage("80.01", 100000))
	eq(t, f.check().Verdict, Admit)
	f.record(FiveHour, Percentage("84.999", 100000))
	eq(t, f.check().Verdict, SkipBank)
}

func TestForecast(t *testing.T) {
	data := []Sample{{5, 10, 5}, {10, 1010, 9000}, {20, 1010, 6000}, {30, 1010, 6010}}
	v, ok := Project(data, 6500)
	eq(t, ok, true)
	eq(t, *v.ETASeconds, int64(490))
	eq(t, v.ProjectedPct, 69.9)
	data[3].CP = 6000
	v, ok = Project(data, 6500)
	eq(t, ok, true)
	eq(t, v.ETASeconds, nil)
	v, _ = Project(data, 6000)
	eq(t, *v.ETASeconds, int64(0))
	_, ok = Project(data[:3], 6500)
	eq(t, ok, false)
}

func TestAtomic(t *testing.T) {
	for _, cp := range []int{100, 200} {
		f := setup()
		f.est(FiveHour, cp, 300)
		f.sample(FiveHour, 8400)
		var wg sync.WaitGroup
		for i := range 10 {
			wg.Go(func() { f.admit(fmt.Sprint(i)) })
		}
		wg.Wait()
		want := 0
		if cp == 100 {
			want = 100
		}
		eq(t, f.reserved(f.step.key(FiveHour)), want)
		eq(t, len(f.Jobs), 10)
		eq(t, len(f.Latches), 0)
	}
}

func TestRunningReservations(t *testing.T) {
	for _, delta := range []int{0, 10} {
		f := setup()
		f.est(FiveHour, 100, 21600)
		f.sample(FiveHour, 8400)
		j := f.runJob(t, "one")
		for i := 1; i < 10; i++ {
			f.now += 60
			f.sample(FiveHour, 8400+i*delta)
			eq(t, f.admit(fmt.Sprint(i)).Verdict, SkipBank)
		}
		eq(t, j.Holds[0].Reason, "")
	}
}

func TestWindows(t *testing.T) {
	f := setup()
	f.step.Windows = []Window{{Name: FiveHour, Optional: true}, {Name: Weekly}, {Name: "model", Model: "sonnet", Optional: true}}
	f.chain(f.step)
	f.sample(Weekly, 8490)
	eq(t, f.admit("fail").Reason, Weekly)
	eq(t, len(f.Jobs["fail"].Holds), 0)
	f.sample(Weekly, 7000)
	f.record("model", Reading{State: Unsupported})
	eq(t, f.admit("warn").Verdict, Warn)
	eq(t, len(f.Jobs["warn"].Holds), 1)
	f.record(FiveHour, Reading{State: Unsupported})
	eq(t, f.check().Verdict, Admit)
	f.now++
	f.sample(Weekly, 7300)
	eq(t, f.check().Verdict, Admit)
	f.now++
	f.sample(Weekly, 7301)
	eq(t, f.check().Reason, "burst")
	f.p.WeeklyLifts["claude"] = Lift{Account: "other", Until: f.now + 1}
	eq(t, f.check().Reason, "burst")
	f.p.WeeklyLifts["claude"] = Lift{Account: "a", Until: f.now + 1}
	eq(t, f.check().Verdict, Warn)
	f.now++
	eq(t, f.check().Verdict, SkipBank)
	f.p.WeeklyLifts["claude"] = Lift{Standing: true}
	f.sample(FiveHour, 8400)
	eq(t, f.check().Reason, FiveHour)
	f.sample(FiveHour, 1000)
	f.sample("model", 8400)
	eq(t, f.admit("model").Reason, "model")
	eq(t, len(f.Jobs["model"].Holds), 0)
	f.now += 601
	eq(t, f.check().Verdict, Warn)
	f.step.OnUnknown = "skip"
	f.chain(f.step)
	eq(t, f.check().Verdict, SkipBank)
	f.Record(f.step.Meter, Answer{Account: "b", Complete: true})
	eq(t, f.check().Reason, "identity_mismatch")
}

func TestCeilings(t *testing.T) {
	f := setup()
	f.step.Below = 0
	f.chain(f.step)
	f.est(FiveHour, 100, 300)
	f.sample(FiveHour, 7950)
	f.p.Caps["sonnet"] = 80
	eq(t, f.check().Verdict, SkipBank)
	f.p.Caps["sonnet"] = 100
	eq(t, f.check().Verdict, Admit)
	f.p.Caps["*"] = 80
	delete(f.p.Caps, "sonnet")
	eq(t, f.check().Verdict, SkipBank)
	f.p.Caps["*"] = 100
	f.p.Windows[f.step.key(FiveHour)] = Limits{Reserve: 20}
	eq(t, f.check().Verdict, SkipBank)
	f.p.Windows = nil
	for bank, v := range map[string]int{"codex": 9000, "claude": 9900, "antigravity-gemini": 9800, "antigravity-third-party": 9800} {
		eq(t, f.p.ceiling(f.step, Key{"a", bank, Weekly}, f.now), v)
	}
	f.step.Windows = []Window{{Name: Weekly}}
	f.step.Below = 80
	f.chain(f.step)
	f.p.WeeklyLifts["claude"] = Lift{Account: "a", Until: f.now + 1}
	f.sample(Weekly, 9950)
	eq(t, f.check().Verdict, Admit)
	f.now++
	eq(t, f.check().Verdict, SkipBank)
	f.p.WeeklyLifts["claude"] = Lift{}
	f.sample(Weekly, 9950)
	eq(t, f.check().Verdict, SkipBank)
	f.p.WeeklyLifts["claude"] = Lift{Standing: true}
	eq(t, f.check().Verdict, Admit)
}

func TestLatches(t *testing.T) {
	for _, reverse := range []bool{false, true} {
		f := setup()
		a, b := f.step, f.step
		b.Below = 95
		b.Model = "other"
		b.Position = 2
		if reverse {
			f.chain(b, a)
		} else {
			f.chain(a, b)
		}
		f.est(FiveHour, 100, 300)
		for _, cp := range []int{8600, 8400, 8200} {
			f.sample(FiveHour, cp)
			eq(t, f.check().Verdict, SkipBank)
			eq(t, f.Check(f.r, b.Target, false).Verdict, Admit)
		}
		f.sample(FiveHour, 8199)
		eq(t, f.check().Verdict, Admit)
		f.p.Caps["*"] = 80
		eq(t, f.check().Verdict, SkipBank)
		eq(t, len(f.Latches), 0)
		f.admit("new")
		eq(t, len(f.Latches), 1)
		f.record(FiveHour, Reading{State: OK, UsedCP: 7800, Reset: 110000})
		eq(t, len(f.Latches), 0)
	}
}
