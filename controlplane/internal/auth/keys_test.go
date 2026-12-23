package auth

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
)

func (e *env) records(t *testing.T) []string {
	t.Helper()
	f, err := filepath.Glob(filepath.Join(e.StagingDir, "*"))
	if err != nil {
		t.Fatal(err)
	}
	// A .used file only retires a name; it records no live item.
	return slices.DeleteFunc(f, func(p string) bool { return strings.HasSuffix(p, ".used") })
}

func TestStageActivateDeactivate(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	k := e.activate(t, id, "canary-one")
	files := e.records(t)
	if len(files) != 1 {
		t.Fatal(files)
	}
	info, err := os.Stat(files[0])
	if err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(files[0])
	if err != nil || info.Mode().Perm() != 0o600 || strings.Contains(string(b), "canary") {
		t.Fatal(info.Mode(), string(b), err)
	}
	if k.Version != 1 || k.Item != "provider/claude/"+id+"/api_key@v1" {
		t.Fatalf("%+v", k)
	}
	k2 := e.activate(t, id, "canary-two")
	if _, old := e.kr.items[k.Item]; old || k2.Version != 2 || len(e.kr.items) != 1 {
		t.Fatal(e.kr.items)
	}
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, sig); err != nil {
		t.Fatal(err)
	}
	if len(e.kr.items) != 0 || len(e.records(t)) != 0 || e.verdict(t, id).Reason != "unconfigured" {
		t.Fatal(e.kr.items, e.records(t))
	}
	if st, err := e.Status(ctx); err != nil || st.Accounts[0].Rollup != RollupUnconfigured {
		t.Fatal(st, err)
	}
	if _, err := e.DeactivateKey(ctx, id); !errors.Is(err, ErrNoKey) {
		t.Fatal(err)
	}
}

func TestStageFailuresRollBack(t *testing.T) {
	for name, breakIt := range map[string]func(*env){
		"keyring set": func(e *env) { e.kr.setErr = errBoom },
		"challenge":   func(e *env) { e.ctl.challengeErr = errBoom },
		"store":       func(e *env) { e.ctl.readErr = errBoom },
		"staging dir": func(e *env) { e.StagingDir = "/dev/null/x" },
	} {
		e := newEnv(t)
		id := e.api(t, "A")
		breakIt(e)
		if _, err := e.StageKey(ctx, id, []byte("k")); err == nil {
			t.Fatal(name)
		}
		if len(e.kr.items) != 0 {
			t.Fatal(name, e.kr.items)
		}
	}
	e := newEnv(t)
	si := e.signIn(t, "u")
	api := e.api(t, "A")
	for _, c := range []struct{ id, key string }{{si, "k"}, {api, ""}, {api, "a\nb"}} {
		if _, err := e.StageKey(ctx, c.id, []byte(c.key)); !errors.Is(err, ErrInvalid) {
			t.Fatal(c, err)
		}
	}
}

func TestActivateFailuresKeepTheOldKey(t *testing.T) {
	for name, c := range map[string]struct {
		breakIt func(*env, StagedKey)
		sig     []byte
	}{
		"bad signature": {func(*env, StagedKey) {}, []byte("no")},
		"commit":        {func(e *env, _ StagedKey) { e.ctl.commitErr = errBoom }, sig},
		"keyring get":   {func(e *env, _ StagedKey) { e.kr.getErr = errBoom }, sig},
		"swapped item":  {func(e *env, k StagedKey) { e.kr.items[k.Item] = []byte("evil") }, sig},
	} {
		e := newEnv(t)
		id := e.api(t, "A")
		first := e.activate(t, id, "one")
		k, err := e.StageKey(ctx, id, []byte("two"))
		if err != nil {
			t.Fatal(err)
		}
		c.breakIt(e, k)
		if err := e.ActivateKey(ctx, k, c.sig); err == nil {
			t.Fatal(name)
		}
		if _, ok := e.kr.items[k.Item]; ok || e.ctl.rows[0].Credential.KeyringItem != first.Item || e.kr.items[first.Item] == nil {
			t.Fatal(name, e.kr.items)
		}
	}
}

func TestActivateEdges(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	// The commit lands but reports an error: the named key must survive.
	k, err := e.StageKey(ctx, id, []byte("one"))
	if err != nil {
		t.Fatal(err)
	}
	e.ctl.commitErr, e.ctl.applyThenFail = errBoom, true
	if err := e.ActivateKey(ctx, k, sig); !errors.Is(err, errBoom) || e.kr.items[k.Item] == nil {
		t.Fatal(err, e.kr.items)
	}
	e.ctl.commitErr, e.ctl.applyThenFail = nil, false
	// Two stages get distinct versions; the older one is stale after the newer.
	older, err1 := e.StageKey(ctx, id, []byte("two"))
	newer, err2 := e.StageKey(ctx, id, []byte("three"))
	if errors.Join(err1, err2) != nil || older.Version != 2 || newer.Version != 3 {
		t.Fatal(older.Version, newer.Version)
	}
	if err := e.ActivateKey(ctx, newer, sig); err != nil {
		t.Fatal(err)
	}
	if err := e.ActivateKey(ctx, older, sig); !errors.Is(err, ErrStale) || len(e.kr.items) != 1 {
		t.Fatal(err, e.kr.items)
	}
	bad, err := e.StageKey(ctx, id, []byte("four"))
	if err != nil {
		t.Fatal(err)
	}
	bad.Pending.Mutation = Mutation{}
	if err := e.ActivateKey(ctx, bad, sig); !errors.Is(err, ErrInvalid) || len(e.kr.items) != 1 {
		t.Fatal(err, e.kr.items)
	}
	if err := e.ActivateKey(ctx, StagedKey{AccountID: "none", Item: bad.Item}, sig); !errors.Is(err, ErrNoAccount) {
		t.Fatal(err)
	}
}

// T10: a failed staging cleanup leaves an inactive item that the sweep deletes.
func TestSweepOrphans(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	live := e.activate(t, id, "live")
	k, err := e.StageKey(ctx, id, []byte("orphan"))
	if err != nil {
		t.Fatal(err)
	}
	e.kr.delErr = errBoom
	if err := e.ActivateKey(ctx, k, []byte("no")); err == nil || !strings.Contains(err.Error(), "auth.staged-key-orphan") {
		t.Fatal(err)
	}
	if o, err := e.Sweep(ctx); err != nil || len(o) != 0 {
		t.Fatal("too young to sweep", o, err)
	}
	e.clock = e.clock.Add(e.Rules.orphanAge())
	if o, err := e.Sweep(ctx); err != nil || len(o) != 1 || o[0] != k.Item {
		t.Fatal(o, err)
	}
	e.kr.delErr = nil
	if o, err := e.Sweep(ctx); err != nil || len(o) != 0 {
		t.Fatal(o, err)
	}
	if len(e.kr.items) != 1 || e.kr.items[live.Item] == nil {
		t.Fatal(e.kr.items)
	}
	if err := os.WriteFile(filepath.Join(e.StagingDir, "bad.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := e.Sweep(ctx); err == nil {
		t.Fatal("corrupt record must be reported")
	}
}

// lateCommit runs commit after the first rows read has taken its snapshot.
type lateCommit struct {
	*fakeControl
	commit func()
}

func (c *lateCommit) Accounts(ctx context.Context) ([]Account, error) {
	rows, err := c.fakeControl.Accounts(ctx)
	if f := c.commit; f != nil {
		c.commit = nil
		f()
	}
	return rows, err
}

func TestSweepKeepsKeyActivatedAfterSnapshot(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	k, err := e.StageKey(ctx, id, []byte("late"))
	if err != nil {
		t.Fatal(err)
	}
	e.clock = e.clock.Add(e.Rules.orphanAge())
	e.Store = &lateCommit{fakeControl: e.ctl, commit: func() {
		if e.mu.TryLock() {
			t.Fatal("Sweep runs unserialised with ActivateKey")
		}
		if err := e.ctl.Commit(ctx, k.Pending.Challenge.ID, k.Pending.Mutation, sig); err != nil {
			t.Fatal(err)
		}
	}}
	if o, err := e.Sweep(ctx); err != nil || len(o) != 0 {
		t.Fatal(o, err)
	}
	if e.kr.items[k.Item] == nil {
		t.Fatal("swept an active key")
	}
}

func TestDeactivateFailures(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	k := e.activate(t, id, "k")
	e.ctl.challengeErr = errBoom
	if _, err := e.DeactivateKey(ctx, id); !errors.Is(err, errBoom) {
		t.Fatal(err)
	}
	e.ctl.challengeErr = nil
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, []byte("no")); err == nil || e.kr.items[k.Item] == nil {
		t.Fatal(err)
	}
	legacy := e.api(t, "B")
	d, err = e.DeactivateKey(ctx, legacy)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, sig); err != nil {
		t.Fatal(err)
	}
	if _, err := e.DeactivateKey(ctx, "none"); !errors.Is(err, ErrNoAccount) {
		t.Fatal(err)
	}
}

// T10 fixtures: the test binary runs as runner R, or as R's child, when
// AUTH_FIXTURE is set.
func TestMain(m *testing.M) {
	switch mode := os.Getenv("AUTH_FIXTURE"); mode {
	case "":
		os.Exit(m.Run())
	case "child":
		if err := os.WriteFile(os.Getenv("AUTH_OUT"), []byte(strings.Join(os.Environ(), "\n")), 0o600); err != nil {
			os.Exit(2)
		}
	default:
		if os.Getenv("CANARY_API_KEY") != "canary-key" {
			os.Exit(3)
		}
		if mode == "clean-runner" {
			_ = os.Unsetenv("CANARY_API_KEY")
		}
		_ = os.Setenv("AUTH_FIXTURE", "child")
		if err := exec.Command(os.Args[0]).Run(); err != nil {
			os.Exit(4)
		}
	}
	os.Exit(0)
}

func TestExec(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	cmd := func() *exec.Cmd { return exec.Command(os.Args[0]) }
	if err := e.Exec(ctx, "fixture", id, cmd()); !errors.Is(err, ErrRunnerNotListed) {
		t.Fatal("the shipped list is empty", err)
	}
	e.Rules.KeyRunners = []string{"fixture"}
	if err := e.Exec(ctx, "fixture", id, cmd()); !errors.Is(err, ErrNoKey) {
		t.Fatal("legacy credential", err)
	}
	k := e.activate(t, id, "canary-key")
	for mode, leaks := range map[string]bool{"clean-runner": false, "leaking-runner": true} {
		out := filepath.Join(t.TempDir(), "env")
		c := cmd()
		c.Env = append(os.Environ(), "AUTH_FIXTURE="+mode, "AUTH_OUT="+out)
		if err := e.Exec(ctx, "fixture", id, c); err != nil {
			t.Fatal(err)
		}
		if err := c.Wait(); err != nil {
			t.Fatal(mode, err)
		}
		b, err := os.ReadFile(out)
		if err != nil || strings.Contains(string(b), "canary-key") != leaks {
			t.Fatal(mode, "leak detection wrong", err)
		}
	}
	if os.Getenv("CANARY_API_KEY") != "" {
		t.Fatal("key in our own environment")
	}
	refuse := func(want error) {
		t.Helper()
		c := cmd()
		if err := e.Exec(ctx, "fixture", id, c); !errors.Is(err, want) || c.Process != nil {
			t.Fatal(err, c.Process)
		}
	}
	e.kr.items[k.Item] = []byte("tampered")
	refuse(ErrFingerprintMismatch)
	e.kr.getErr = ErrLocked
	refuse(ErrLocked)
	e.Providers = fakeProviders{"claude": {APIKey: true}}
	refuse(ErrUnsupported)
	e.Providers = fakeProviders{}
	if err := e.Exec(ctx, "fixture", id, cmd()); err == nil {
		t.Fatal("no provider")
	}
	if err := e.Exec(ctx, "fixture", "none", cmd()); !errors.Is(err, ErrNoAccount) {
		t.Fatal(err)
	}
}

// A change signed after its row moved is refused; the other change survives.
func TestCommitRefusesAMovedRow(t *testing.T) {
	disable := func(e *env, id string) Pending {
		t.Helper()
		p, err := e.SetState(ctx, id, Disabled)
		if err != nil {
			t.Fatal(err)
		}
		return p
	}

	// State changes while a key activation is pending.
	e := newEnv(t)
	id := e.api(t, "A")
	k, err := e.StageKey(ctx, id, []byte("one"))
	if err != nil {
		t.Fatal(err)
	}
	e.commit(t, disable(e, id), nil)
	if err := e.ActivateKey(ctx, k, sig); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if e.ctl.rows[0].State != Disabled || len(e.kr.items) != 0 {
		t.Fatal(e.ctl.rows[0], e.kr.items)
	}

	// The key rotates while a state change and a key removal are pending.
	e = newEnv(t)
	id = e.api(t, "A")
	e.activate(t, id, "one")
	p := disable(e, id)
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	k = e.activate(t, id, "two")
	if err := e.Commit(ctx, p, sig); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, sig); !errors.Is(err, ErrStale) {
		t.Fatal(err)
	}
	if a := e.ctl.rows[0]; a.State != Active || a.Credential == nil || a.Credential.KeyringItem != k.Item || e.kr.items[k.Item] == nil {
		t.Fatal(a, e.kr.items)
	}

	// The sign-in being retired changes while its replacement is pending.
	e = newEnv(t)
	old := e.signIn(t, "one")
	p, err = e.RegisterSignIn(ctx, "claude", "main", "two")
	if err != nil {
		t.Fatal(err)
	}
	e.commit(t, disable(e, old), nil)
	if err := e.Commit(ctx, p, sig); !errors.Is(err, ErrStale) || len(e.ctl.rows) != 1 || e.ctl.rows[0].State != Disabled {
		t.Fatal(err, e.ctl.rows)
	}
}

func TestCommitRefusesKeyChanges(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	k, err := e.StageKey(ctx, id, []byte("k1"))
	if err != nil {
		t.Fatal(err)
	}
	if err := e.Commit(ctx, k.Pending, sig); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	if err := e.ActivateKey(ctx, k, sig); err != nil {
		t.Fatal(err)
	}
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.Commit(ctx, d.Pending, sig); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, sig); err != nil {
		t.Fatal(err)
	}
}

func TestKeyCommitsCheckTheOp(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	k, err := e.StageKey(ctx, id, []byte("k1"))
	if err != nil {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, k, sig); !errors.Is(err, ErrInvalid) || e.ctl.rows[0].Credential.KeyringItem == k.Item || e.kr.items[k.Item] == nil {
		t.Fatal(err, e.ctl.rows[0], e.kr.items)
	}
	// Otherwise valid: only the op is wrong.
	bad := k
	bad.Pending.Mutation.Op = "credential.api_key.delete"
	if err := e.ActivateKey(ctx, bad, sig); !errors.Is(err, ErrInvalid) || e.ctl.rows[0].Credential.KeyringItem == k.Item {
		t.Fatal(err, e.ctl.rows[0])
	}
	k = e.activate(t, id, "k2")
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.ActivateKey(ctx, d, sig); !errors.Is(err, ErrInvalid) || e.ctl.rows[0].Credential == nil || e.kr.items[k.Item] == nil {
		t.Fatal(err, e.ctl.rows[0], e.kr.items)
	}
}

// A signature covers only the mutation it was challenged for: a challenge
// paired with a rewritten one commits nothing.
func TestCommitRefusesARewrittenMutation(t *testing.T) {
	for name, c := range map[string]struct {
		deactivate bool // challenge from DeactivateKey, else from StageKey
		rewrite    func(*Mutation)
		commit     func(*env, StagedKey) error
	}{
		"stage via Commit": {false,
			func(m *Mutation) { m.Op = "account.state.set" },
			func(e *env, k StagedKey) error { return e.Commit(ctx, k.Pending, sig) }},
		"deactivate via Commit": {true,
			func(m *Mutation) { m.Op = "account.state.set" },
			func(e *env, k StagedKey) error { return e.Commit(ctx, k.Pending, sig) }},
		"stage via CommitDeactivate": {false,
			func(m *Mutation) { m.Op = "credential.api_key.delete" },
			func(e *env, k StagedKey) error { return e.CommitDeactivate(ctx, k, sig) }},
		"deactivate via ActivateKey": {true,
			func(m *Mutation) {
				a := m.Expect[0]
				m.Op, m.Put = "credential.api_key.set", []Account{a}
			},
			func(e *env, k StagedKey) error {
				k.Version = k.Pending.Mutation.Put[0].Credential.KeyVersion + 1
				return e.ActivateKey(ctx, k, sig)
			}},
		"row edited in place": {false,
			func(m *Mutation) { m.Put[0].State = Removed },
			func(e *env, k StagedKey) error { return e.ActivateKey(ctx, k, sig) }},
		"expect edited in place": {true,
			func(m *Mutation) { m.Expect[0].Credential = &Credential{} },
			func(e *env, k StagedKey) error { return e.CommitDeactivate(ctx, k, sig) }},
	} {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			id := e.api(t, "A")
			live := e.activate(t, id, "one")
			var k StagedKey
			var err error
			if c.deactivate {
				k, err = e.DeactivateKey(ctx, id)
			} else {
				k, err = e.StageKey(ctx, id, []byte("two"))
			}
			if err != nil {
				t.Fatal(err)
			}
			before, err := e.ctl.Accounts(ctx)
			if err != nil {
				t.Fatal(err)
			}
			c.rewrite(&k.Pending.Mutation)
			if err := c.commit(e, k); !errors.Is(err, ErrInvalid) {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(e.ctl.rows, before) || e.kr.items[live.Item] == nil {
				t.Fatal(e.ctl.rows, e.kr.items)
			}
		})
	}
}

// A StagedKey is caller-supplied: a rejected one must not delete an item this
// package never staged.
func TestForgedItemIsNotDeleted(t *testing.T) {
	const other = "provider/other/item"
	e := newEnv(t)
	id := e.api(t, "A")
	e.kr.items[other] = []byte("keep")
	k, err := e.StageKey(ctx, id, []byte("one"))
	if err != nil {
		t.Fatal(err)
	}
	k.Item = other
	wrongOp := k
	wrongOp.Pending.Mutation = Mutation{}
	noAccount := k
	noAccount.AccountID = "none"
	stale := k
	stale.Version = 0
	e.activate(t, id, "live")
	for name, bad := range map[string]StagedKey{"mismatch": k, "wrong op": wrongOp, "no account": noAccount, "stale": stale} {
		if err := e.ActivateKey(ctx, bad, sig); err == nil || e.kr.items[other] == nil {
			t.Fatal(name, err, e.kr.items)
		}
	}
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	d.Item = other
	if err := e.CommitDeactivate(ctx, d, sig); err != nil || e.kr.items[other] == nil {
		t.Fatal(err, e.kr.items)
	}
}

func TestItemNamesAreNeverReused(t *testing.T) {
	e := newEnv(t)
	id := e.api(t, "A")
	seen := map[string]bool{}
	stage := func() StagedKey {
		t.Helper()
		k, err := e.StageKey(ctx, id, []byte("k"))
		if err != nil || seen[k.Item] {
			t.Fatal(err, "reused ", k.Item)
		}
		seen[k.Item] = true
		return k
	}
	// A failed activation.
	if err := e.ActivateKey(ctx, stage(), []byte("no")); err == nil {
		t.Fatal("activated")
	}
	k := stage()
	if k.Version != 2 {
		t.Fatal(k.Version)
	}
	// A deactivation leaves no credential to count from.
	if err := e.ActivateKey(ctx, k, sig); err != nil {
		t.Fatal(err)
	}
	d, err := e.DeactivateKey(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if err := e.CommitDeactivate(ctx, d, sig); err != nil {
		t.Fatal(err)
	}
	stage()
}
