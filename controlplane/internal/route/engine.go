package route

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"
)

// Engine decides which model may take a job. Every field but Ledger is required.
type Engine struct {
	Store     Store
	Policies  Policies
	Providers Providers
	Auth      Auth
	Quota     Quota
	Procs     Procs
	Receipts  Receipts
	Ledger    Ledger
	Platform  string
	Now       func() time.Time
}

// Request is the canonical request. It holds no live state.
type Request struct {
	Kind, Repo, Lane, Model, Depth string
	Profile, Ticket, Leg, Home     string
	AuthorFamily                   string
	Slot                           int
	Corpus, Flags                  []string
}

type Target struct{ Provider, Access, Model, Depth string }

// Result is a typed verdict. Word is the one stdout token a shim prints.
type Result struct {
	Verdict, Word, Reason, State, Nonce string
	Replayed                            bool
	Target                              Target
	Binding                             []byte
	Warnings, Trace                     []string
}

type binding struct {
	DispatchID, Fingerprint, Home, PolicyRef string
	Owner                                    Proc
	Head                                     int64
	Position                                 int
	AccountID, AccountKey, Delegate          string
	Target                                   Target
}

func sum(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func (q Request) fingerprint() string {
	q.Corpus = slices.Sorted(slices.Values(q.Corpus))
	q.Flags = slices.Sorted(slices.Values(q.Flags))
	b, _ := json.Marshal(q) // strings and ints only: cannot fail
	return sum(b)
}

// run is the one way out of the engine: any store failure is a refusal.
func (e *Engine) run(write bool, op, id string, fn func(Tx, int64) (Result, error)) (Result, error) {
	var r Result
	do := e.Store.Read
	if write {
		do = e.Store.Write
	}
	err := do(func(tx Tx) error {
		head, err := tx.Head()
		if err != nil {
			return err
		}
		r, err = fn(tx, head)
		return err
	})
	switch {
	case errors.Is(err, ErrBusy):
		r, err = Result{Verdict: "BUSY"}, nil
	case errors.Is(err, ErrLocked):
		r, err = Result{Verdict: "LOCKED"}, nil
	case err != nil:
		r = Result{Verdict: "ERROR"}
	}
	r.Word = table.word(r.Verdict)
	if write && e.Ledger != nil {
		e.Ledger.Append(Event{id, op, r.Verdict, r.Reason})
	}
	return r, err
}

// resolve is the one resolver of admit, check, handoff and claim. A non-empty
// code is a refusal that writes nothing.
func (e *Engine) resolve(tx Tx, q Request) (role string, c Chain, code string, err error) {
	if q.Kind == "" || q.Repo == "" {
		return "", c, "request_incomplete", nil
	}
	if role = table.role(q.Kind); role == "" {
		return "", c, "role_unresolved", nil
	}
	if role == "reviewer" && q.Slot > 1 {
		role = "second_reviewer"
	}
	found := false
	for _, repo := range []string{q.Repo, "*"} {
		if c, found, err = e.Policies.Lookup(tx, repo, role); err != nil || found {
			break
		}
	}
	if err == nil && !found {
		c, err = e.Policies.Default(tx, role)
	}
	if err == nil && needsOtherFamily(role, c) && q.AuthorFamily == "" {
		code = "author_unresolved"
	}
	return role, c, code, err
}

// filter is every check that needs no account and no meter.
func (e *Engine) filter(q Request, role string, c Chain, s Step) string {
	if !e.Providers.Enabled(s.Provider) {
		return "provider_off"
	}
	rail := table.rail(s)
	if rail == "" {
		return "rail_unknown"
	}
	// A floor step launches no model: its own proof path judges the family.
	m, known := e.Providers.Model(s.Provider, s.Model)
	if rail != "claude_floor" {
		if !known {
			return "model_unknown"
		}
		if !table.capable(m.Class, e.Policies.Floor(q.Kind)) {
			return "below_capability"
		}
	}
	corpora, denial := q.Corpus, "egress"
	if len(corpora) == 0 {
		corpora, denial = e.Providers.Corpora(), "corpus_unresolved"
		if len(corpora) == 0 {
			return denial
		}
	}
	for _, corpus := range corpora {
		if !e.Providers.Allows(s.Provider, corpus) {
			return denial
		}
	}
	if rail != "claude_floor" && needsOtherFamily(role, c) && !otherFamily(q.AuthorFamily, m.Family) {
		return "same_family"
	}
	return ""
}

func (e *Engine) account(tx Tx, s Step, now int64) (Account, string, error) {
	api := ""
	if s.Access == "api_key" {
		if api = s.APIAccount; api == "" {
			return Account{}, "unprovisioned", nil
		}
	}
	a, ok, err := e.Auth.Account(tx, s.Provider, s.Access, api)
	switch {
	case err != nil || !ok:
		return a, "unprovisioned", err
	case !a.Active:
		return a, "account_disabled", nil
	case a.Health != "ok":
		return a, "auth_" + a.Health, nil
	case now-a.CheckedAt > table.Seconds.HealthMaxAge:
		return a, "auth_stale", nil
	case s.Access != "api_key" && a.Observed != a.Key:
		return a, "identity_mismatch", nil
	}
	return a, "", nil
}

// proven reads the credential fresh, in the launch home for a sign-in. A read
// that fails proves nothing.
func (e *Engine) proven(a Account, s Step, home string) bool {
	if s.Access == "api_key" {
		return e.Auth.Proof(a) == nil
	}
	got, err := e.Auth.Identity(a, home)
	return err == nil && got == a.Key
}

// ruledOut is the retry group's memory. It can only remove a step.
func ruledOut(group []Row, ref string, position int, now int64) string {
	for _, r := range group {
		if r.PolicyRef != ref || r.Position != position || now-r.Created >= table.Seconds.RetryMemory {
			continue
		}
		switch r.Reason {
		case "rate_limited", "credential_rejected", "credit_below_floor", "account_refusal_ambiguous":
			return "provider_refused"
		}
		switch r.Outcome {
		case "refused_d2":
			return "api_account_dry"
		case "refused_shape":
			return "delegate_shape"
		case "lost":
			return "api_delegation_lost"
		}
	}
	return ""
}

func refuse(tx Tx, row Row, verdict, reason string, trace []string) (Result, error) {
	row.State, row.Verdict, row.Reason = "refused", verdict, reason
	return Result{Verdict: verdict, Reason: reason, State: row.State, Trace: trace}, tx.Put(row)
}

// Admit decides once per dispatch id and reserves. It never permits a spawn:
// Handoff does.
func (e *Engine) Admit(q Request, id string, owner Proc) (Result, error) {
	return e.run(true, "admit", id, func(tx Tx, head int64) (Result, error) {
		now := e.Now().Unix()
		if err := e.sweep(tx, now); err != nil {
			return Result{}, err
		}
		fp := q.fingerprint()
		old, seen, err := tx.Get(id)
		if err != nil {
			return Result{}, err
		}
		if seen {
			if old.Fingerprint != fp {
				return Result{Verdict: "CONFLICT-REUSE"}, nil
			}
			// The receipt, never the binding.
			verdict, reason := old.State, ""
			switch old.State {
			case "admitted":
				verdict = old.Verdict
			case "refused":
				verdict, reason = old.Verdict, old.Reason
			}
			return Result{Verdict: verdict, Reason: reason, State: old.State, Replayed: true}, nil
		}
		if e.Platform == "darwin" {
			return Result{Verdict: "UNSUPPORTED-PLATFORM"}, nil
		}
		group, err := tx.Group(fp)
		if err != nil {
			return Result{}, err
		}
		row := Row{ID: id, Fingerprint: fp, Group: fp, Ordinal: 1, Owner: owner, Created: now}
		open := false
		for _, r := range group {
			row.Ordinal = max(row.Ordinal, r.Ordinal+1)
			open = open || r.State == "delegated" && r.Outcome == ""
		}
		if open {
			return refuse(tx, row, "delegation_open", "delegation_open", nil)
		}
		role, chain, code, err := e.resolve(tx, q)
		if err != nil || code != "" {
			return Result{Verdict: code}, err
		}
		last, reason := "UNPROVISIONED", "unprovisioned"
		var trace []string
		for _, s := range e.ordered(q, chain) {
			if !s.Enabled {
				continue
			}
			rail := table.rail(s)
			skip := e.filter(q, role, chain, s)
			if skip == "" {
				skip = ruledOut(group, chain.Ref, s.Position, now)
			}
			if skip == "" && rail == "api_7069" && (s.APIAccount == "" || !table.delegable(q, role)) {
				skip = "delegate_shape"
			}
			b := binding{DispatchID: id, Fingerprint: fp, Owner: owner, Head: head, PolicyRef: chain.Ref, Position: s.Position}
			if skip == "" && rail == "api_7069" {
				b.Delegate = s.APIAccount
				raw, err := json.Marshal(b)
				if err != nil {
					return Result{}, err
				}
				row.State, row.Verdict, row.Delegate = "delegated", "DELEGATE", s.APIAccount
				row.PolicyRef, row.Position, row.BindingSHA = chain.Ref, s.Position, sum(raw)
				return Result{Verdict: row.Verdict, State: row.State, Binding: raw,
					Trace: append(trace, s.Provider+"=DELEGATE")}, tx.Put(row)
			}
			if skip == "" && rail == "claude_floor" {
				return refuse(tx, row, "claude_floor_not_managed", "claude_floor_not_managed", trace)
			}
			var a Account
			if skip == "" {
				if a, skip, err = e.account(tx, s, now); err != nil {
					return Result{}, err
				}
			}
			if skip != "" {
				last, reason = skip, skip
				trace = append(trace, s.Provider+"="+skip)
				continue
			}
			got, err := e.Quota.Evaluate(tx, Ask{s, a, rail, role, now})
			if err != nil {
				return Result{}, err
			}
			trace = append(trace, s.Provider+"="+got.Verdict)
			switch got.Verdict {
			case "ADMIT", "ADMIT-WARN":
				b.Home, b.AccountID, b.AccountKey = q.Home, a.ID, a.Key
				b.Target = Target{s.Provider, s.Access, s.Model, s.Depth}
				raw, err := json.Marshal(b)
				if err != nil {
					return Result{}, err
				}
				ttl := got.TTL
				if ttl <= 0 {
					ttl = table.Seconds.DefaultLifetime
				}
				row.State, row.Verdict, row.Account = "admitted", got.Verdict, a.ID
				row.PolicyRef, row.Position, row.BindingSHA, row.Expires = chain.Ref, s.Position, sum(raw), now+ttl
				if err := tx.Put(row); err != nil {
					return Result{}, err
				}
				return Result{Verdict: got.Verdict, State: row.State, Target: b.Target, Binding: raw,
					Warnings: got.Warnings, Trace: trace}, tx.Reserve(id, got.Holds, row.Expires)
			case "SKIPPED-FLEET":
				return refuse(tx, row, got.Verdict, got.Reason, trace)
			case "SKIPPED-BANK":
				last, reason = got.Verdict, got.Reason
			default:
				last, reason = "quota_unknown", "quota_unknown"
			}
		}
		switch chain.WhenExhausted {
		case "wait", "ask":
			last = strings.ToUpper(chain.WhenExhausted)
		}
		return refuse(tx, row, last, reason, trace)
	})
}

// Check answers for the one step the caller will run. It never walks the chain
// and writes nothing.
func (e *Engine) Check(q Request, provider, access, model string) (Result, error) {
	return e.run(false, "check", "", func(tx Tx, _ int64) (Result, error) {
		role, chain, code, err := e.resolve(tx, q)
		if err != nil || code != "" {
			return Result{Verdict: code}, err
		}
		var match []Step
		for _, s := range chain.Steps {
			if s.Enabled && s.Provider == provider && s.Access == access && s.Model == model && (q.Depth == "" || s.Depth == q.Depth) {
				match = append(match, s)
			}
		}
		if len(match) != 1 {
			if len(match) == 0 {
				return Result{Verdict: "target_not_in_policy"}, nil
			}
			return Result{Verdict: "target_ambiguous"}, nil
		}
		s, now := match[0], e.Now().Unix()
		if skip := e.filter(q, role, chain, s); skip != "" {
			return Result{Verdict: skip, Reason: skip}, nil
		}
		rail := table.rail(s)
		switch {
		case rail == "claude_floor" && (role == "reviewer" || role == "second_reviewer"):
			return Result{Verdict: "CLAUDE-FLOOR"}, nil
		case rail == "claude_floor":
			return Result{Verdict: "claude_floor_not_managed"}, nil
		case rail == "api_7069" && e.Platform == "darwin":
			return Result{Verdict: "UNSUPPORTED-PLATFORM"}, nil
		case rail == "api_7069":
			return Result{Verdict: "DELEGATE"}, nil
		}
		a, skip, err := e.account(tx, s, now)
		if err != nil {
			return Result{}, err
		}
		if skip == "" && !e.proven(a, s, q.Home) {
			skip = "identity_mismatch"
		}
		if skip != "" {
			return Result{Verdict: skip, Reason: skip}, nil
		}
		got, err := e.Quota.Evaluate(tx, Ask{s, a, rail, role, now})
		if err != nil {
			return Result{}, err
		}
		return Result{Verdict: got.Verdict, Reason: got.Reason, Warnings: got.Warnings,
			Target: Target{s.Provider, s.Access, s.Model, s.Depth}}, nil
	})
}
