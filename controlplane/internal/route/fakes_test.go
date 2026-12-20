package route

import (
	"maps"
	"slices"
	"sync"
	"testing"
	"time"
)

// world is every seam at once: an in-memory store whose Write is serialised and
// rolls back on error, plus canned policy, provider, sign-in and quota facts.
type world struct {
	mu, evMu sync.Mutex
	rows     map[string]Row
	holds    map[string][]Hold
	head     int64
	lockErr  error
	busyErr  error
	chains   map[string]Chain
	floor    string
	off      map[string]bool
	denied   map[string]bool // provider + "/" + corpus
	accounts map[string]Account
	identity map[string]string // home + "/" + account id
	used     map[string]int    // provider -> centi-points
	cond     string
	verdict  string
	dead     map[int]bool
	receipts map[string]Receipt
	events   []Event
	now      int64
}

type memTx struct {
	w     *world
	rows  map[string]Row
	holds map[string][]Hold
}

func (w *world) Write(fn func(Tx) error) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.busyErr != nil {
		return w.busyErr
	}
	tx := &memTx{w, maps.Clone(w.rows), maps.Clone(w.holds)}
	if err := fn(tx); err != nil {
		return err
	}
	w.rows, w.holds = tx.rows, tx.holds
	return nil
}

func (w *world) Read(fn func(Tx) error) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	return fn(&memTx{w, maps.Clone(w.rows), maps.Clone(w.holds)})
}

func (t *memTx) Head() (int64, error) { return t.w.head, t.w.lockErr }
func (t *memTx) fill(r Row) Row       { r.OpenHolds = len(t.holds[r.ID]); return r }
func (t *memTx) Get(id string) (Row, bool, error) {
	r, ok := t.rows[id]
	return t.fill(r), ok, nil
}
func (t *memTx) list(keep func(Row) bool) []Row {
	var out []Row
	for _, id := range slices.Sorted(maps.Keys(t.rows)) {
		if r := t.fill(t.rows[id]); keep(r) {
			out = append(out, r)
		}
	}
	return out
}
func (t *memTx) Group(g string) ([]Row, error) {
	return t.list(func(r Row) bool { return r.Group == g }), nil
}
func (t *memTx) Open() ([]Row, error) { return t.list(func(Row) bool { return true }), nil }
func (t *memTx) Put(r Row) error      { t.rows[r.ID] = r; return nil }
func (t *memTx) Reserve(id string, h []Hold, _ int64) error {
	t.holds[id] = h
	return nil
}
func (t *memTx) Release(id, _ string) error { delete(t.holds, id); return nil }

func (w *world) Lookup(_ Tx, repo, role string) (Chain, bool, error) {
	c, ok := w.chains[repo+"/"+role]
	return c, ok, nil
}
func (w *world) Default(_ Tx, role string) (Chain, error) { return w.chains["*/"+role], nil }
func (w *world) Floor(string) string                      { return w.floor }

func (w *world) Enabled(p string) bool { return !w.off[p] }
func (w *world) Model(provider, model string) (Model, bool) {
	m, ok := map[string]Model{
		"anthropic/opus":    {"anthropic", "deep"},
		"anthropic/haiku":   {"anthropic", "leaf"},
		"openai/gpt":        {"openai", "deep"},
		"antigravity/opus":  {"anthropic", "deep"},
		"openrouter/mistra": {"mistral", "deep"},
		"grok/grok":         {"xai", "deep"},
	}[provider+"/"+model]
	return m, ok
}
func (w *world) Allows(provider, corpus string) bool { return !w.denied[provider+"/"+corpus] }
func (w *world) Corpora() []string                   { return []string{"code", "vault"} }

func (w *world) Account(_ Tx, provider, access, api string) (Account, bool, error) {
	a, ok := w.accounts[provider+"/"+access+"/"+api]
	return a, ok, nil
}
func (w *world) Identity(a Account, home string) (string, error) {
	return w.identity[home+"/"+a.ID], nil
}
func (w *world) Proof(Account) error { return nil }

// Evaluate allows one 100 cp job while used + open holds + 100 fits 8500.
func (w *world) Evaluate(tx Tx, a Ask) (Reading, error) {
	if w.verdict != "" {
		return Reading{Verdict: w.verdict}, nil
	}
	held := 0
	for _, hs := range tx.(*memTx).holds {
		for _, h := range hs {
			if h.Bank == a.Step.Provider {
				held += h.Cp
			}
		}
	}
	if w.used[a.Step.Provider]+held+100 > 8500 {
		return Reading{Verdict: "SKIPPED-BANK", Reason: "5h"}, nil
	}
	return Reading{Verdict: "ADMIT", Holds: []Hold{{a.Step.Provider, "5h", 100}}, TTL: 3000}, nil
}
func (w *world) Settle(Tx, int64) error        { return nil }
func (w *world) Condition(Row) (string, error) { return w.cond, nil }
func (w *world) Alive(p Proc) bool             { return !w.dead[p.PID] }

// Append runs outside the store lock, so it takes its own.
func (w *world) Append(e Event) {
	w.evMu.Lock()
	defer w.evMu.Unlock()
	w.events = append(w.events, e)
}

func (w *world) Receipt(id, kind string) (Receipt, bool, error) {
	r, ok := w.receipts[id+"."+kind]
	return r, ok, nil
}
func (w *world) Create(id, kind string, r Receipt) (bool, error) {
	if _, ok := w.receipts[id+"."+kind]; ok {
		return false, nil
	}
	w.receipts[id+"."+kind] = r
	return true, nil
}

func signed(id string) Account {
	return Account{ID: id, Key: id + "-key", Observed: id + "-key", Health: "ok", Active: true, CheckedAt: 1000}
}

func step(n int, provider, access, model string) Step {
	return Step{Position: n, Kind: "model", Provider: provider, Access: access, Model: model, Depth: "deep", Enabled: true}
}

func newWorld(t *testing.T) (*world, *Engine) {
	t.Helper()
	w := &world{chains: map[string]Chain{}, rows: map[string]Row{}, holds: map[string][]Hold{}, head: 7, off: map[string]bool{}, denied: map[string]bool{},
		accounts: map[string]Account{}, identity: map[string]string{}, used: map[string]int{}, dead: map[int]bool{},
		receipts: map[string]Receipt{}, now: 1000}
	for _, p := range []string{"anthropic", "openai", "antigravity", "grok"} {
		a := signed(p)
		w.accounts[p+"/sign_in/"] = a
		w.identity["/launch/"+a.ID] = a.Key
	}
	two := []Step{step(1, "anthropic", "sign_in", "opus"), step(2, "openai", "sign_in", "gpt")}
	for _, role := range []string{"builder", "reviewer", "judge", "planner", "helper", "chief", "second_reviewer"} {
		w.chains["*/"+role] = Chain{Ref: "p-" + role, Steps: two, WhenExhausted: "wait"}
	}
	e := &Engine{Store: w, Policies: w, Providers: w, Auth: w, Quota: w, Procs: w, Receipts: w, Ledger: w,
		Platform: "linux", Now: func() time.Time { return time.Unix(w.now, 0) }}
	return w, e
}

var (
	owner   = Proc{PID: 10, Start: 1}
	session = Proc{PID: 11, Start: 2}
)

func req(kind string) Request {
	return Request{Kind: kind, Repo: "himmel", Home: "/launch", Corpus: []string{"code"}, Profile: "worker-impl"}
}
