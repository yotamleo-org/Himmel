package auth

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"slices"
	"sync"
	"testing"
	"time"
)

var errBoom = errors.New("boom")

type fakeKeyring struct {
	items                            map[string][]byte
	setErr, getErr, delErr, probeErr error
}

func (k *fakeKeyring) Set(_ context.Context, item string, b []byte) error {
	if k.setErr != nil {
		return k.setErr
	}
	k.items[item] = slices.Clone(b)
	return nil
}

func (k *fakeKeyring) Get(_ context.Context, item string) ([]byte, error) {
	if k.getErr != nil {
		return nil, k.getErr
	}
	b, ok := k.items[item]
	if !ok {
		return nil, errors.New("no item")
	}
	return b, nil
}

func (k *fakeKeyring) Delete(_ context.Context, item string) error {
	if k.delErr != nil {
		return k.delErr
	}
	delete(k.items, item)
	return nil
}

func (k *fakeKeyring) Probe(context.Context) error { return k.probeErr }

type fakeProviders map[string]Capabilities

func (p fakeProviders) Capabilities(_ context.Context, id string) (Capabilities, error) {
	c, ok := p[id]
	if !ok {
		return c, errors.New("no provider")
	}
	return c, nil
}

// fakeControl is both the store and the signer.
type fakeControl struct {
	mu                         sync.Mutex // makes Accounts and Commit atomic
	rows                       []Account
	health                     map[string]Health
	pending                    map[string]Mutation
	n                          int
	readErr, healthErr, putErr error
	challengeErr, commitErr    error
	applyThenFail              bool
}

func (c *fakeControl) Accounts(context.Context) ([]Account, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return slices.Clone(c.rows), c.readErr
}

func (c *fakeControl) Health(_ context.Context, id string) (Health, bool, error) {
	h, ok := c.health[id]
	return h, ok, c.healthErr
}

func (c *fakeControl) PutHealth(_ context.Context, h Health) error {
	if c.putErr != nil {
		return c.putErr
	}
	c.health[h.AccountID] = h
	return nil
}

func (c *fakeControl) Challenge(_ context.Context, m Mutation) (Challenge, error) {
	if c.challengeErr != nil {
		return Challenge{}, c.challengeErr
	}
	c.n++
	id := fmt.Sprint(c.n)
	m.Put, m.Expect = cloneRows(m.Put), cloneRows(m.Expect)
	c.pending[id] = m
	return Challenge{ID: id}, nil
}

// cloneRows copies rows and their credentials, keeping nil as nil.
func cloneRows(rows []Account) []Account {
	out := slices.Clone(rows)
	for i, a := range out {
		if a.Credential != nil {
			cred := *a.Credential
			out[i].Credential = &cred
		}
	}
	return out
}

func (c *fakeControl) Commit(_ context.Context, id string, got Mutation, sig []byte) error {
	if c.commitErr != nil && !c.applyThenFail {
		return c.commitErr
	}
	if string(sig) != "ok" {
		return errors.New("bad signature")
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	m, ok := c.pending[id]
	if !ok || !reflect.DeepEqual(m, got) {
		return ErrInvalid
	}
	for _, p := range m.Put {
		same := func(a Account) bool { return a.ID == p.ID }
		i, j := slices.IndexFunc(c.rows, same), slices.IndexFunc(m.Expect, same)
		if (i < 0) != (j < 0) || (i >= 0 && !reflect.DeepEqual(c.rows[i], m.Expect[j])) {
			return ErrStale
		}
	}
	next := slices.Clone(c.rows)
	for _, p := range m.Put {
		if i := slices.IndexFunc(next, func(a Account) bool { return a.ID == p.ID }); i >= 0 {
			next[i] = p
		} else {
			next = append(next, p)
		}
	}
	signIns := map[string]int{}
	for _, a := range next {
		if a.Kind == SignIn && a.State != Removed {
			signIns[a.ProviderID]++
		}
	}
	for _, p := range m.Put {
		if signIns[p.ProviderID] > 1 {
			return ErrSecondSignIn
		}
	}
	c.rows = next
	return c.commitErr
}

type fakeProber struct {
	res ProbeResult
	err error
}

func (p *fakeProber) Probe(context.Context, Account) (ProbeResult, error) { return p.res, p.err }

type env struct {
	*Service
	kr    *fakeKeyring
	ctl   *fakeControl
	probe *fakeProber
	clock time.Time
}

var (
	ctx = context.Background()
	sig = []byte("ok")
)

func newEnv(t *testing.T) *env {
	t.Helper()
	rules, err := DefaultRules()
	if err != nil {
		t.Fatal(err)
	}
	e := &env{
		kr:    &fakeKeyring{items: map[string][]byte{}},
		ctl:   &fakeControl{health: map[string]Health{}, pending: map[string]Mutation{}},
		probe: &fakeProber{},
		clock: time.Unix(1_000_000, 0),
	}
	e.Service = &Service{Rules: rules, Keyring: e.kr, Store: e.ctl, Signer: e.ctl, Prober: e.probe,
		Providers: fakeProviders{
			"claude":     {SignIn: true, APIKey: true, KeyEnv: "CANARY_API_KEY", LoginCommand: "claude /login"},
			"codex":      {SignIn: true},
			"openrouter": {APIKey: true},
		},
		StagingDir: t.TempDir(), Now: func() time.Time { return e.clock }}
	return e
}

func (e *env) commit(t *testing.T, p Pending, err error) string {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
	if err := e.Commit(ctx, p, sig); err != nil {
		t.Fatal(err)
	}
	return p.Mutation.Put[len(p.Mutation.Put)-1].ID
}

func (e *env) api(t *testing.T, label string) string {
	t.Helper()
	p, err := e.AddAPIAccount(ctx, "claude", label)
	return e.commit(t, p, err)
}

func (e *env) signIn(t *testing.T, identity string) string {
	t.Helper()
	p, err := e.AddSignIn(ctx, "claude", "main", identity)
	return e.commit(t, p, err)
}

func (e *env) activate(t *testing.T, id, key string) StagedKey {
	t.Helper()
	k, err := e.StageKey(ctx, id, []byte(key))
	if err != nil {
		t.Fatal(err)
	}
	if err := e.ActivateKey(ctx, k, sig); err != nil {
		t.Fatal(err)
	}
	return k
}

func (e *env) healthy(t *testing.T, id, identity string) {
	t.Helper()
	e.probe.res, e.probe.err = ProbeResult{State: OK, Identity: identity}, nil
	if _, err := e.Check(ctx, id); err != nil {
		t.Fatal(err)
	}
}

func (e *env) verdict(t *testing.T, id string) Verdict {
	t.Helper()
	v, err := e.Availability(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	return v
}
