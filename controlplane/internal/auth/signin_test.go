package auth

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
)

// T12 and OR-3. The Check 25 driver runs this test.
func TestSingleSignInPerProvider(t *testing.T) {
	e := newEnv(t)
	p, err := e.AddSignIn(ctx, "claude", "main", "uuid-a")
	if err != nil {
		t.Fatalf("first sign-in account refused: %v", err)
	}
	e.commit(t, p, nil)
	t.Log("first sign-in account: accepted")
	if _, err := e.AddSignIn(ctx, "claude", "other", "uuid-b"); !errors.Is(err, ErrSecondSignIn) {
		t.Fatalf("second sign-in account: got %v, want ErrSecondSignIn", err)
	}
	t.Log("second sign-in account for the same provider: refused")
	if _, err := e.AddSignIn(ctx, "claude", "home-2", "uuid-a"); !errors.Is(err, ErrDuplicateAccount) {
		t.Fatalf("same identity from another home: %v", err)
	}
	e.api(t, "A")
	e.api(t, "B")
	t.Log("two API-key accounts beside it: accepted")
	q, err := e.AddSignIn(ctx, "codex", "main", "uuid-b")
	e.commit(t, q, err)
}

func TestCommitRechecksSignIn(t *testing.T) {
	e := newEnv(t)
	a, err1 := e.AddSignIn(ctx, "claude", "a", "uuid-a")
	b, err2 := e.AddSignIn(ctx, "claude", "b", "uuid-b")
	if err := errors.Join(err1, err2); err != nil {
		t.Fatal(err)
	}
	e.commit(t, a, nil)
	if err := e.Commit(ctx, b, sig); !errors.Is(err, ErrSecondSignIn) {
		t.Fatalf("got %v", err)
	}
}

// barrierStore holds every read until all readers have read, so each Commit
// pre-check sees the rows from before either commit.
type barrierStore struct {
	Store
	read *sync.WaitGroup
}

func (b barrierStore) Accounts(ctx context.Context) ([]Account, error) {
	rows, err := b.Store.Accounts(ctx)
	b.read.Done()
	b.read.Wait()
	return rows, err
}

func TestConcurrentSignInCommits(t *testing.T) {
	e := newEnv(t)
	a, err1 := e.AddSignIn(ctx, "claude", "a", "uuid-a")
	b, err2 := e.AddSignIn(ctx, "claude", "b", "uuid-b")
	if err := errors.Join(err1, err2); err != nil {
		t.Fatal(err)
	}
	var read sync.WaitGroup
	read.Add(2)
	e.Store = barrierStore{e.ctl, &read}
	done := make(chan error, 2)
	for _, p := range []Pending{a, b} {
		go func() { done <- e.Commit(ctx, p, sig) }()
	}
	first, second := <-done, <-done
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, ErrSecondSignIn) {
		t.Fatalf("got %v and %v, want one commit and one ErrSecondSignIn", first, second)
	}
	if len(e.ctl.rows) != 1 {
		t.Fatalf("%+v", e.ctl.rows)
	}
}

func TestLoginChangeIsObservedNeverDriven(t *testing.T) {
	e := newEnv(t)
	old := e.signIn(t, "uuid-a")
	e.healthy(t, old, AccountKey("uuid-a"))
	if v := e.verdict(t, old); !v.Usable {
		t.Fatalf("%+v", v)
	}
	if cmd, err := e.SignInHelp(ctx, "claude"); err != nil || cmd != "claude /login" {
		t.Fatal(cmd, err)
	}
	e.healthy(t, old, AccountKey("uuid-b"))
	for range 2 { // competing admissions both skip
		if v := e.verdict(t, old); v.Usable || v.Reason != "identity_mismatch" {
			t.Fatalf("%+v", v)
		}
	}
	st, err := e.Status(ctx)
	if err != nil || st.Accounts[0].Alert != UnregisteredAlert("claude") || st.Accounts[0].Rollup != RollupDegraded {
		t.Fatalf("%+v %v", st, err)
	}
	p, err := e.RegisterSignIn(ctx, "claude", "new", "uuid-b")
	id := e.commit(t, p, err)
	if _, err := e.Availability(ctx, old); !errors.Is(err, ErrNoAccount) {
		t.Fatal("old account still there", err)
	}
	if v := e.verdict(t, id); v.Usable || v.Reason != "auth_unknown" {
		t.Fatalf("unprobed new account: %+v", v)
	}
	// Going back to the first identity reuses its removed row.
	p, err = e.RegisterSignIn(ctx, "claude", "back", "uuid-a")
	if got := e.commit(t, p, err); got != old || len(e.ctl.rows) != 2 {
		t.Fatal(got, len(e.ctl.rows))
	}
}

func TestHealth(t *testing.T) {
	e := newEnv(t)
	id := e.signIn(t, "uuid-a")
	key := AccountKey("uuid-a")
	for _, c := range []struct {
		res    ProbeResult
		err    error
		state  HealthState
		reason string
		rollup Rollup
	}{
		{ProbeResult{State: OK, Identity: key}, nil, OK, "", RollupOK},
		{ProbeResult{State: OK}, nil, Unknown, "auth_unknown", RollupDegraded},
		{ProbeResult{State: OK, Identity: key}, errBoom, Unknown, "auth_unknown", RollupDegraded},
		{ProbeResult{}, ErrLocked, Locked, "auth_locked", RollupDegraded},
		{ProbeResult{State: "nonsense"}, nil, Unknown, "auth_unknown", RollupDegraded},
		{ProbeResult{State: Expired}, nil, Expired, "auth_expired", RollupExpired},
		{ProbeResult{State: Rejected}, nil, Rejected, "auth_rejected", RollupRevoked},
		{ProbeResult{State: NotInstalled}, nil, NotInstalled, "auth_not_installed", RollupUnconfigured},
	} {
		e.probe.res, e.probe.err = c.res, c.err
		h, err := e.Check(ctx, id)
		if err != nil || h.State != c.state {
			t.Fatalf("%+v: %+v %v", c, h, err)
		}
		st, err := e.Status(ctx)
		if err != nil || st.Accounts[0].Rollup != c.rollup || st.Accounts[0].Verdict.Reason != c.reason {
			t.Fatalf("%+v: %+v %v", c, st, err)
		}
	}
	e.healthy(t, id, key)
	e.clock = e.clock.Add(e.Rules.healthMaxAge() + 1)
	if v := e.verdict(t, id); v.Reason != "auth_unknown" {
		t.Fatalf("stale: %+v", v)
	}
}

func TestAccountStates(t *testing.T) {
	e := newEnv(t)
	id := e.signIn(t, "uuid-a")
	p, err := e.SetState(ctx, id, Disabled)
	e.commit(t, p, err)
	if v := e.verdict(t, id); v.Reason != "account_disabled" {
		t.Fatalf("%+v", v)
	}
	p, err = e.SetState(ctx, id, Active)
	e.commit(t, p, err)
	if _, err := e.SetState(ctx, id, "x"); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	p, err = e.SetState(ctx, id, Removed)
	e.commit(t, p, err)
	if st, err := e.Status(ctx); err != nil || len(st.Accounts) != 0 {
		t.Fatalf("%+v %v", st, err)
	}
	if _, err := e.SetState(ctx, id, Active); !errors.Is(err, ErrNoAccount) {
		t.Fatal(err)
	}
}

// C.7 and T13.
func TestServeDownAndLockedKeyring(t *testing.T) {
	e := newEnv(t)
	si := e.signIn(t, "uuid-a")
	api := e.api(t, "A")
	legacy := e.api(t, "B")
	e.activate(t, api, "k")
	e.healthy(t, si, AccountKey("uuid-a"))
	e.healthy(t, api, "")
	e.healthy(t, legacy, "")
	e.kr.probeErr = ErrLocked
	if v := e.verdict(t, api); v.Reason != "auth_locked" {
		t.Fatalf("%+v", v)
	}
	if !e.verdict(t, si).Usable || !e.verdict(t, legacy).Usable {
		t.Fatal("sign-in and legacy steps must be unaffected")
	}
	e.ServeDown = true
	st, err := e.Status(ctx)
	if err != nil || !st.Degraded || !st.ReadOnly {
		t.Fatalf("%+v %v", st, err)
	}
	for _, a := range st.Accounts {
		if a.Verdict.Usable || a.Verdict.Reason != "LOCKED" {
			t.Fatalf("%+v", a)
		}
	}
	e.kr.probeErr = nil
	if !e.verdict(t, si).Usable {
		t.Fatal("serve down with an unlocked keyring still admits")
	}
	_, e1 := e.AddSignIn(ctx, "codex", "m", "u")
	_, e2 := e.AddAPIAccount(ctx, "claude", "C")
	_, e3 := e.StageKey(ctx, api, []byte("k2"))
	_, e4 := e.DeactivateKey(ctx, api)
	_, e5 := e.SetState(ctx, si, Disabled)
	_, e6 := e.RegisterSignIn(ctx, "claude", "m", "u")
	_, e7 := e.Sweep(ctx)
	for _, err := range []error{e1, e2, e3, e4, e5, e6, e7, e.Commit(ctx, Pending{}, sig),
		e.ActivateKey(ctx, StagedKey{}, sig), e.CommitDeactivate(ctx, StagedKey{}, sig)} {
		if !errors.Is(err, ErrReadOnly) {
			t.Fatal(err)
		}
	}
}

func TestInputRefusals(t *testing.T) {
	e := newEnv(t)
	check := func(err, want error) {
		t.Helper()
		if !errors.Is(err, want) {
			t.Fatalf("got %v want %v", err, want)
		}
	}
	_, err := e.AddSignIn(ctx, "a/b", "l", "u")
	check(err, ErrInvalid)
	_, err = e.AddSignIn(ctx, "claude", " ", "u")
	check(err, ErrInvalid)
	_, err = e.AddSignIn(ctx, "claude", "l", "")
	check(err, ErrInvalid)
	_, err = e.AddSignIn(ctx, "openrouter", "l", "u")
	check(err, ErrUnsupported)
	_, err = e.AddAPIAccount(ctx, "codex", "l")
	check(err, ErrUnsupported)
	_, err = e.SignInHelp(ctx, "openrouter")
	check(err, ErrUnsupported)
	e.api(t, "A")
	_, err = e.AddAPIAccount(ctx, "claude", "A")
	check(err, ErrDuplicateAccount)
	if _, err := e.SignInHelp(ctx, "nope"); err == nil {
		t.Fatal("unknown provider")
	}
	if _, err := e.AddAPIAccount(ctx, "nope", "l"); err == nil {
		t.Fatal("unknown provider")
	}
}

func TestStoreErrorsFailClosed(t *testing.T) {
	e := newEnv(t)
	id := e.signIn(t, "uuid-a")
	e.ctl.readErr = errBoom
	_, e1 := e.AddSignIn(ctx, "codex", "m", "u")
	_, e2 := e.RegisterSignIn(ctx, "codex", "m", "u")
	_, e3 := e.Availability(ctx, id)
	_, e4 := e.Status(ctx)
	_, e5 := e.Check(ctx, id)
	_, e6 := e.Sweep(ctx)
	for _, err := range []error{e1, e2, e3, e4, e5, e6, e.Commit(ctx, Pending{}, sig)} {
		if !errors.Is(err, errBoom) {
			t.Fatal(err)
		}
	}
	e.ctl.readErr, e.ctl.putErr, e.ctl.healthErr, e.ctl.challengeErr = nil, errBoom, errBoom, errBoom
	_, e1 = e.Check(ctx, id)
	_, e2 = e.Availability(ctx, id)
	_, e3 = e.Status(ctx)
	_, e4 = e.SetState(ctx, id, Disabled)
	for _, err := range []error{e1, e2, e3, e4} {
		if !errors.Is(err, errBoom) {
			t.Fatal(err)
		}
	}
	e.kr.probeErr = errBoom
	if _, err := e.Availability(ctx, id); !errors.Is(err, errBoom) {
		t.Fatal(err)
	}
}

func TestIdentityHashAndRules(t *testing.T) {
	// printf abc | sha256sum | cut -c1-16
	if got := AccountKey("abc"); got != "ba7816bf8f01cfea" {
		t.Fatal(got)
	}
	if APIAccountKey("p", "l") != AccountKey("p:l") {
		t.Fatal("api key hash")
	}
	for _, bad := range []string{`{`, `{"nope":1}`, `{"max_oauth_per_provider":2}`,
		`{"health_states":{"ok":{"rollup":"x"}}}`} {
		if _, err := ParseRules([]byte(bad)); err == nil || !strings.Contains(err.Error(), "auth rules") {
			t.Fatal(bad, err)
		}
	}
	r, err := DefaultRules()
	if err != nil || len(r.HealthStates) != 10 || r.HealthMaxAgeS != 3600 || r.OrphanSweepS != 600 || len(r.KeyRunners) != 0 {
		t.Fatalf("%+v %v", r, err)
	}
	for s, sr := range r.HealthStates {
		if sr.Usable != (s == OK) {
			t.Fatal("only ok is usable", s)
		}
	}
	if (&Service{}).now().IsZero() {
		t.Fatal("clock")
	}
}
