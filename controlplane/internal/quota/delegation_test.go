// Promise: A retry cannot start a second runner while a prior claim could still launch.
package quota

import (
	"errors"
	"fmt"
	"sync"
	"testing"
)

type files struct {
	data     map[bool][]byte
	onCreate func(bool)
	broken   bool
}

func (fs *files) Read(_ string, auth bool) ([]byte, error) { return fs.data[auth], nil }
func (fs *files) ExclusiveCreate(_ string, auth bool, data []byte) (bool, error) {
	if fs.broken {
		return false, errors.New("disk")
	}
	if fs.onCreate != nil {
		fs.onCreate(auth)
	}
	if fs.data[auth] != nil {
		return false, nil
	}
	fs.data[auth] = data
	return true, nil
}

func delegate(t *testing.T) (*fixture, *files, Result) {
	t.Helper()
	f := setup()
	f.step.Path = API7069
	f.step.Access = "api_key"
	f.step.DelegateAccount = "A"
	f.step.Meter = Meter{}
	f.chain(f.step)
	fs := &files{data: map[bool][]byte{}}
	f.Files = fs
	v := f.admit("id")
	eq(t, v.Verdict, Delegate)
	eq(t, v.Token(), "NO-LAUNCH")
	j := f.Jobs["id"]
	eq(t, j.Account, "")
	eq(t, j.Expires, int64(0))
	eq(t, len(j.Holds), 0)
	return f, fs, v
}

func (fs *files) publish(nonce string, exit int) {
	phase := "refused"
	if exit == 0 {
		phase = "authorized"
	}
	fs.data[false] = canonical(record{Correlation: "id", Nonce: nonce, Phase: "result", PID: 8, Start: 1, Exit: &exit})
	fs.data[true] = canonical(record{Correlation: "id", Nonce: nonce, Phase: phase})
}

func TestClaimRace(t *testing.T) {
	f, _, v := delegate(t)
	eq(t, f.Delegated("id", f.owner).Reason, "NOT-CLAIMED")
	eq(t, f.DelegateClaim("id", f.child, f.r, v.Binding).Reason, "NOT-OWNER")
	eq(t, f.DelegateClaim("id", f.owner, f.r, nil).Reason, "binding_mismatch")
	f.p.Head++
	eq(t, f.DelegateClaim("id", f.owner, f.r, v.Binding).Reason, "policy_changed")
	f.p.Head--
	results := make(chan Result, 10)
	var wg sync.WaitGroup
	for range 10 {
		wg.Go(func() { results <- f.DelegateClaim("id", f.owner, f.r, v.Binding) })
	}
	wg.Wait()
	close(results)
	count := 0
	for r := range results {
		if r.Nonce != "" {
			count++
			eq(t, len(r.Nonce), 32)
		} else {
			eq(t, r.Reason, "ALREADY-CLAIMED")
		}
	}
	eq(t, count, 1)
	eq(t, f.Delegated("id", f.child).Reason, "NOT-CLAIMANT")
	eq(t, f.admit("new").Reason, "delegation_open")
	eq(t, f.admit("id").Nonce, "")
	eq(t, f.Jobs["new"].Ordinal, 2)
}

func TestUnclaimed(t *testing.T) {
	f, _, v := delegate(t)
	f.now += 599
	eq(t, f.admit("blocked").Reason, "delegation_open")
	f.now++
	eq(t, f.DelegateClaim("id", f.owner, f.r, v.Binding).Reason, "DELEGATION-EXPIRED")
	eq(t, f.Jobs["id"].Outcome, Unclaimed)
	eq(t, f.admit("new").Verdict, Delegate)
}

func TestOutcomes(t *testing.T) {
	for exit, want := range map[int]Outcome{0: Accepted, 11: Dry, 10: Fleet, 2: BadShape, 30: Lost} {
		t.Run(fmt.Sprint(exit), func(t *testing.T) {
			f, fs, v := delegate(t)
			nonce := f.DelegateClaim("id", f.owner, f.r, v.Binding).Nonce
			fs.publish(nonce, exit)
			eq(t, f.Delegated("id", f.owner).Outcome, want)
			fs.publish(nonce, 11)
			eq(t, f.Delegated("id", f.owner).Outcome, want)
			next := f.admit("second")
			switch want {
			case Dry:
				eq(t, next.Reason, "api_account_dry")
			case Lost:
				eq(t, next.Reason, "api_delegation_lost")
			case BadShape:
				eq(t, next.Reason, "delegate_shape")
			default:
				eq(t, next.Verdict, Delegate)
				return
			}
			f.now += retrySeconds
			eq(t, f.admit("third").Verdict, Delegate)
		})
	}
}

func TestReceiptValidationAndFence(t *testing.T) {
	for _, mode := range []string{"absent", "started", "nonce", "auth", "invalid", "pid", "exit", "correlation", "race", "broken"} {
		t.Run(mode, func(t *testing.T) {
			f, fs, v := delegate(t)
			nonce := f.DelegateClaim("id", f.owner, f.r, v.Binding).Nonce
			fs.publish(nonce, 0)
			switch mode {
			case "absent", "broken":
				fs.data = map[bool][]byte{}
				fs.broken = mode == "broken"
			case "started", "race":
				fs.data[false] = []byte(`{"phase":"started"}`)
				delete(fs.data, true)
			case "nonce":
				fs.publish("foreign", 0)
			case "auth":
				fs.data[true] = canonical(record{Correlation: "id", Phase: "refused", Nonce: nonce})
			case "invalid":
				fs.data[false] = []byte("{")
			case "pid", "exit", "correlation":
				x := 0
				r := record{Correlation: "id", Phase: "result", Nonce: nonce, PID: 1, Start: 2, Exit: &x}
				if mode == "pid" {
					r.Start = 0
				} else if mode == "exit" {
					r.Exit = nil
				} else {
					r.Correlation = "bad"
				}
				fs.data[false] = canonical(r)
			}
			f.now += 119
			eq(t, f.Delegated("id", f.owner).Reason, "PENDING")
			f.now++
			if mode == "race" {
				fs.onCreate = func(auth bool) {
					if auth {
						fs.publish(nonce, 10)
					}
				}
				eq(t, f.Delegated("id", f.owner).Outcome, Fleet)
				return
			}
			if mode == "broken" {
				eq(t, f.Delegated("id", f.owner).Reason, "PENDING")
				fs.broken = false
			}
			eq(t, f.Delegated("id", f.owner).Outcome, Lost)
			if mode == "absent" || mode == "broken" {
				eq(t, fs.data[false] != nil, true)
			} else {
				eq(t, fs.data[true] != nil, true)
			}
			fs.publish(nonce, 0)
			eq(t, f.Delegated("id", f.owner).Outcome, Lost)
		})
	}
}

// A runner that won the authorization file before the fence has spent its
// permission: the claim stays open until the deadline, then closes lost and the
// retry group does not delegate the step again.
func TestAuthorizedWithoutResult(t *testing.T) {
	for _, dead := range []bool{false, true} {
		f, fs, v := delegate(t)
		nonce := f.DelegateClaim("id", f.owner, f.r, v.Binding).Nonce
		auth := canonical(record{Correlation: "id", Nonce: nonce, Phase: "authorized"})
		fs.data[false] = []byte(`{"phase":"started"}`)
		fs.data[true] = auth
		f.alive[f.owner] = !dead
		f.now += 179
		f.Sweep()
		eq(t, f.Jobs["id"].Outcome, Outcome(""))
		f.alive[f.owner] = true // admit needs a live owner
		eq(t, f.admit("early").Reason, "delegation_open")
		f.now++
		f.Sweep()
		eq(t, f.Jobs["id"].Outcome, Lost)
		eq(t, string(fs.data[true]), string(auth))
		eq(t, f.admit("late").Reason, "api_delegation_lost")
	}
}

func TestSampleWithoutSampler(t *testing.T) {
	f := setup()
	f.Sampler = nil
	eq(t, f.Sample(f.step.Meter, false), false)
}

func TestRecovery(t *testing.T) {
	for _, dead := range []bool{false, true} {
		f, fs, v := delegate(t)
		nonce := f.DelegateClaim("id", f.owner, f.r, v.Binding).Nonce
		if dead {
			f.alive[f.owner] = false
			fs.publish(nonce, 11)
			f.Sweep()
			eq(t, f.Jobs["id"].Outcome, Dry)
			continue
		}
		f.now += 179
		f.Sweep()
		eq(t, f.Jobs["id"].Outcome, Outcome(""))
		f.now++
		f.Sweep()
		eq(t, f.Jobs["id"].Outcome, Lost)
		eq(t, fs.data[false] != nil, true)
	}
}

func TestClaimAgainstReplacement(t *testing.T) {
	for _, age := range []int64{599, 600} {
		f, _, v := delegate(t)
		f.now += age
		var claim, replacement Result
		var wg sync.WaitGroup
		wg.Go(func() { claim = f.DelegateClaim("id", f.owner, f.r, v.Binding) })
		wg.Go(func() { replacement = f.admit("new") })
		wg.Wait()
		if age == 599 {
			eq(t, len(claim.Nonce), 32)
			eq(t, replacement.Reason, "delegation_open")
		} else {
			eq(t, claim.Reason, "DELEGATION-EXPIRED")
			eq(t, replacement.Verdict, Delegate)
		}
	}
}

func TestD7Shape(t *testing.T) {
	f, _, v := delegate(t)
	f.r.D7Eligible = false
	eq(t, f.DelegateClaim("id", f.owner, f.r, v.Binding).Token(), "NO-LAUNCH")
	eq(t, f.Jobs["id"].Nonce, "")
	f.r.Ticket = "different"
	eq(t, f.admit("shape").Reason, "delegate_shape")
	f.r.D7Eligible = true
	f.step.DelegateAccount = "auto"
	f.chain(f.step)
	eq(t, f.admit("account").Reason, "delegate_shape")
}

func TestDelegationNeedsFiles(t *testing.T) {
	f := setup()
	f.step.Path = API7069
	f.step.Access = "api_key"
	f.step.DelegateAccount = "A"
	f.step.Meter = Meter{}
	f.chain(f.step)
	eq(t, f.admit("id").Reason, "delegate_unavailable")
	eq(t, f.admit("next").Reason, "delegate_unavailable")
}
