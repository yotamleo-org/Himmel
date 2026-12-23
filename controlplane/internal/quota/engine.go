package quota

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
)

type Mode int

const (
	PolicyOnly Mode = iota
	Read
	Write
)

// Store supplies a consistent snapshot, serializing Write transactions across
// callers (five-second busy timeout). PolicyOnly must not open live tables.
// An error means no commit. The callback runs synchronously exactly once on success.
type Store interface {
	Transaction(Mode, func(Policy, *State)) error
}

type Process struct {
	PID   int
	Start int64
}

func (o Process) valid() bool { return o.PID > 0 && o.Start > 0 }

type Engine struct {
	Store Store
	Now   func() int64
	Alive func(Process) bool
	// Proof checks the actual login in home or the exact API key label/fingerprint.
	// It must use local credentials only. Network sampling is separate.
	Proof    func(Step, string) bool
	Platform string
	Files    CorrelationFiles
	Sampler  *Sampler
	Emit     func(Trace) bool
}

func (e *Engine) platform() string {
	if e.Platform == "" {
		return runtime.GOOS
	}
	return e.Platform
}

type Phase string

const (
	Admitted  Phase = "admitted"
	HandedOff Phase = "handed_off"
	Running   Phase = "running"
	Ended     Phase = "ended"
	Overlong  Phase = "overlong"
	Expired   Phase = "expired"
	Cancelled Phase = "cancelled"
	Refused   Phase = "refused"
	Delegated Phase = "delegated"
)

type Job struct {
	ID, Group                                string
	Ordinal, Position                        int
	Head, Created, Expires, Granted, EndedAt int64
	Phase                                    Phase
	Path                                     Path
	Meter
	Owner, Session               Process
	Hash                         [32]byte
	Holds                        []Hold
	Decision                     Decision
	Refusal, Doctor              string
	DelegateAccount              string
	Claimant                     Process
	Claimed                      int64
	Nonce                        string
	Outcome                      Outcome
	TraceEmitted, HandoffEmitted bool
	RefusalReported              bool
}

type Trace struct {
	ID, Kind string
	Decision Decision
	Head     int64
}

type Result struct {
	Decision
	Phase           Phase
	Head            int64
	Binding         []byte
	Replayed, Retry bool
	Nonce           string
	Outcome         Outcome
}

func fail(reason string) Result { return Result{Decision: deny(Refuse, reason)} }
func (e *Engine) run(mode Mode, sweep bool, fn func(Policy, *State, int64) Result) Result {
	result := Result{Decision: deny(Locked, "unverified")}
	err := e.Store.Transaction(mode, func(p Policy, st *State) {
		if !p.Verified {
			return
		}
		now := e.Now()
		if sweep {
			e.sweep(p, st, now)
		}
		result = fn(p, st, now)
		if !result.Replayed {
			result.Head = p.Head
		}
	})
	if err != nil {
		return Result{Decision: deny(Busy, "store")}
	}
	if mode == Write && e.Emit != nil && result.Verdict != Locked {
		e.flush()
	}
	return result
}

func copyDecision(d Decision) Decision {
	d.Warnings = slices.Clone(d.Warnings)
	d.Skipped = slices.Clone(d.Skipped)
	return d
}

// Trace delivery is at least once. The ledger deduplicates by (ID,Kind).
func (e *Engine) flush() {
	var pending []Trace
	if err := e.Store.Transaction(Read, func(p Policy, st *State) {
		if !p.Verified {
			return
		}
		for _, j := range st.Jobs {
			if !j.TraceEmitted {
				pending = append(pending, Trace{j.ID, "admission", copyDecision(j.Decision), j.Head})
			}
			if j.Granted != 0 && !j.HandoffEmitted {
				pending = append(pending, Trace{j.ID, "handoff", copyDecision(j.Decision), j.Head})
			}
		}
	}); err != nil {
		return
	}
	for _, t := range pending {
		if !e.Emit(t) {
			continue
		}
		e.Store.Transaction(Write, func(p Policy, st *State) {
			if j := st.Jobs[t.ID]; p.Verified && j != nil && j.Head == t.Head {
				if t.Kind == "admission" {
					j.TraceEmitted = true
				} else {
					j.HandoffEmitted = true
				}
			}
		})
	}
}

func canonical(v any) []byte {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}

func fingerprint(r Request, role string) string {
	r.Corpus = append([]string{}, r.Corpus...)
	slices.Sort(r.Corpus)
	r.Corpus = slices.Compact(r.Corpus)
	return fmt.Sprintf("%x", sha256.Sum256(canonical(struct {
		Role, Kind, Repo, Lane, Model, Depth, Profile, Ticket, Leg, Home string
		Corpus                                                           []string
	}{role, r.Kind, r.Repo, r.Lane, r.Model, r.Depth, r.Profile, r.Ticket, r.Leg, r.Home, r.Corpus})))
}

type binding struct {
	ID              string `json:"dispatch_id"`
	Fingerprint     string `json:"fingerprint"`
	PID             int    `json:"owner_pid"`
	Start           int64  `json:"owner_started_at"`
	Home            string `json:"home,omitempty"`
	Head            int64  `json:"head_seq"`
	Ref             string `json:"policy_ref"`
	Position        int    `json:"step_position"`
	Account         string `json:"account_id,omitempty"`
	AccountKey      string `json:"account_key,omitempty"`
	DelegateAccount string `json:"delegate_account,omitempty"`
	Target          Target `json:"target,omitzero"`
}

func bind(j *Job, s Step, r Request) []byte {
	b := binding{ID: j.ID, Fingerprint: j.Group, PID: j.Owner.PID, Start: j.Owner.Start, Head: j.Head, Ref: s.Ref, Position: s.Position}
	if s.Path == API7069 {
		b.DelegateAccount = s.DelegateAccount
	} else {
		b.Home, b.Account, b.AccountKey, b.Target = r.Home, s.Account, s.AccountKey, s.Target
	}
	raw := canonical(b)
	j.Hash = sha256.Sum256(raw)
	return raw
}

func (e *Engine) verify(p Policy, j *Job, r Request, raw []byte, delegate bool) (Step, string) {
	var b binding
	role, c, why := p.resolve(r)
	if len(raw) == 0 {
		return Step{}, "binding_unavailable"
	}
	if sha256.Sum256(raw) != j.Hash || json.Unmarshal(raw, &b) != nil || b.ID != j.ID || b.PID != j.Owner.PID || b.Start != j.Owner.Start ||
		b.Fingerprint != fingerprint(r, role) || !delegate && b.Home != r.Home {
		return Step{}, "binding_mismatch"
	}
	if b.Head != p.Head {
		return Step{}, "policy_changed"
	}
	if why == "" {
		for _, s := range c.Steps {
			if s.Ref != b.Ref || s.Position != b.Position || s.Path != j.Path || p.filter(r, s) != "" || s.shape(r, role, e.platform()) != "" {
				continue
			}
			if delegate {
				if s.Path == API7069 && b.DelegateAccount == s.DelegateAccount && b.DelegateAccount == j.DelegateAccount {
					return s, ""
				}
			} else if s.Target == b.Target && s.Account == b.Account && s.AccountKey == b.AccountKey && s.Meter == j.Meter {
				return s, ""
			}
		}
	}
	return Step{}, "receipt_mismatch"
}

func (e *Engine) proof(st *State, s Step, r Request, now int64) bool {
	return filepath.IsAbs(r.Home) && filepath.Clean(r.Home) == r.Home && st.health(s, now) == "" && e.Proof != nil && e.Proof(s, r.Home)
}

// Check evaluates one fixed target. Policy-only results never grant launch.
func (e *Engine) Check(r Request, t Target, policyOnly bool) Result {
	mode := Read
	if policyOnly {
		mode = PolicyOnly
	}
	return e.run(mode, false, func(p Policy, st *State, now int64) Result {
		role, c, why := p.resolve(r)
		if why != "" {
			return fail(why)
		}
		if t.Depth != "" && t.Depth != r.Depth && r.Depth != "" {
			return fail("target_not_in_policy")
		}
		s, why := c.match(t, r.Depth)
		if why != "" {
			return fail(why)
		}
		if t.Depth != "" && t.Depth != s.Depth {
			return fail("target_not_in_policy")
		}
		if why = p.filter(r, s); why != "" {
			return fail(why)
		}
		if policyOnly {
			return Result{Decision: Decision{Verdict: Admit, Target: s.Target}}
		}
		if why = s.shape(r, role, e.platform()); why != "" {
			return fail(why)
		}
		if s.Path == ClaudeFloor {
			return Result{Decision: deny(Floor, "claude-floor")}
		}
		if s.Path == API7069 {
			return fail("delegate_required")
		}
		if !e.proof(st, s, r, now) {
			return fail("identity_mismatch")
		}
		return Result{Decision: st.evaluate(p, s, role, now, false).Decision}
	})
}

var dispatchID = regexp.MustCompile(`^[A-Za-z0-9-]{1,80}$`)

func (e *Engine) Admit(id string, owner Process, r Request) Result {
	if !dispatchID.MatchString(id) || !owner.valid() || !filepath.IsAbs(r.Home) || filepath.Clean(r.Home) != r.Home {
		return fail("request_incomplete")
	}
	if e.Sampler != nil && e.platform() != "darwin" {
		e.refresh(r)
	}
	return e.run(Write, true, func(p Policy, st *State, now int64) Result {
		role, c, why := p.resolve(r)
		group := fingerprint(r, role)
		if j := st.Jobs[id]; j != nil {
			if j.Group != group {
				return Result{Decision: deny(Conflict, "fingerprint")}
			}
			d := copyDecision(j.Decision)
			d.Launch = j.Phase == Admitted && d.Launch
			return Result{Decision: d, Phase: j.Phase, Replayed: true, Head: j.Head, Outcome: j.Outcome}
		}
		if e.platform() == "darwin" {
			return Result{Decision: deny(UnsupportedPlatform, "unsupported_platform")}
		}
		if why != "" {
			return fail(why)
		}
		if !e.Alive(owner) {
			return fail("NOT-OWNER")
		}
		j := &Job{ID: id, Group: group, Ordinal: 1, Head: p.Head, Created: now, Phase: Refused, Path: "none"}
		open := false
		for _, old := range st.Jobs {
			if old.Group != group {
				continue
			}
			j.Ordinal = max(j.Ordinal, old.Ordinal+1)
			open = open || old.Phase == Delegated && old.Outcome == ""
		}
		var raw []byte
		if open {
			j.Decision = deny(Refuse, "delegation_open")
		} else {
			raw = e.choose(p, st, j, owner, r, role, c, now)
		}
		st.Jobs[id] = j
		return Result{Decision: copyDecision(j.Decision), Phase: j.Phase, Binding: raw}
	})
}

func (e *Engine) choose(p Policy, st *State, j *Job, owner Process, r Request, role string, c Chain, now int64) []byte {
	var skips []Skip
	last := deny(Refuse, "exhausted")
	for _, s := range c.Steps {
		if !s.Enabled {
			continue
		}
		reason := p.filter(r, s)
		if reason == "" {
			reason = st.memory(j.Group, s, now)
		}
		if reason == "" {
			reason = s.shape(r, role, e.platform())
		}
		if reason == "" && s.Path == API7069 && e.Files == nil {
			reason = "delegate_unavailable"
		}
		if reason == "" && s.Path == ClaudeFloor {
			j.Decision = deny(Refuse, "claude_floor_not_managed")
			j.Decision.Skipped = skips
			return nil
		}
		if reason == "" && s.Path == API7069 {
			j.Phase, j.Owner, j.Path, j.Position, j.DelegateAccount = Delegated, owner, s.Path, s.Position, s.DelegateAccount
			j.Decision = deny(Delegate, "delegate "+j.ID+" "+s.DelegateAccount)
			j.Decision.Skipped = skips
			return bind(j, s, r)
		}
		if reason == "" {
			reason = st.health(s, now)
		}
		if reason != "" {
			last = deny(Refuse, reason)
			if reason == "unprovisioned" {
				last.Verdict = Unprovisioned
			}
		} else {
			v := st.evaluate(p, s, role, now, true)
			if v.Launch {
				j.Phase, j.Owner, j.Path, j.Position, j.Meter = Admitted, owner, s.Path, s.Position, s.Meter
				j.Expires, j.Holds = now+v.lifetime, v.holds
				for i := range j.Holds {
					j.Holds[i].Expires = j.Expires
				}
				j.Decision = v.Decision
				j.Decision.Skipped = skips
				return bind(j, s, r)
			}
			last = v.Decision
		}
		skips = append(skips, Skip{s.Position, last.Reason})
	}
	if c.Exhausted == Ask || c.Exhausted == Wait {
		last.Verdict = c.Exhausted
		last.Reason = strings.ToLower(string(c.Exhausted))
	}
	last.Skipped = skips
	j.Decision = last
	return nil
}
