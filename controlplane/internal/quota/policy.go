package quota

import (
	"math"
)

type Path string

const (
	Subscription Path = "subscription"
	API7069      Path = "api_7069"
	OpenAI       Path = "api_openai"
	Balance      Path = "usd_balance"
	Cooldown     Path = "cooldown"
	ClaudeFloor  Path = "claude_floor"
)

type Verdict string

const (
	Admit               Verdict = "ADMIT"
	Warn                Verdict = "ADMIT-WARN"
	SkipBank            Verdict = "SKIPPED-BANK"
	SkipFleet           Verdict = "SKIPPED-FLEET"
	Delegate            Verdict = "DELEGATE"
	Floor               Verdict = "CLAUDE-FLOOR"
	Wait                Verdict = "WAIT"
	Ask                 Verdict = "ASK"
	Refuse              Verdict = "NO-LAUNCH"
	Locked              Verdict = "LOCKED"
	Busy                Verdict = "BUSY"
	Conflict            Verdict = "CONFLICT-REUSE"
	Unprovisioned       Verdict = "UNPROVISIONED"
	UnsupportedPlatform Verdict = "UNSUPPORTED-PLATFORM"
)

type Target struct {
	Provider string `json:"provider"`
	Access   string `json:"access"`
	Model    string `json:"model"`
	Depth    string `json:"depth"`
}

type Request struct {
	Kind, Repo, Lane, Model, Depth, Profile, Ticket, Leg, Home string
	Corpus                                                     []string
	// Set by the launcher adapter only after checking all D7 constraints.
	D7Eligible bool
}

type Step struct {
	Target
	Meter
	Path                             Path
	Ref                              string // signed policy/position/event or derived table digest
	Position                         int
	Enabled, ProviderEnabled, Active bool
	AccountKey, DelegateAccount      string
	Windows                          []Window
	Below                            int
	OnUnknown                        string
	RequireNoCooldown                bool
}

type Scope struct{ Repo, Role string }
type Chain struct {
	Steps     []Step
	Exhausted Verdict
}

// Policy contains the verified head and ordered steps. The route adapter supplies
// catalog roles, derived defaults, capability/family checks and the matrix evaluator.
type Policy struct {
	Head              int64
	Verified          bool
	Roles             map[string]string
	Chains            map[Scope]Chain
	Derived           map[string]Chain
	Classes           []string
	Egress            func(class, provider string) string
	Capable, FamilyOK func(Request, Step) bool
	Caps              map[string]int // "*" is global
	WeeklyLifts       map[string]Lift
	Windows           map[Key]Limits
	Estimates         map[EstimateKey]Estimate
}

func (p Policy) resolve(r Request) (string, Chain, string) {
	if r.Kind == "" || r.Repo == "" {
		return "", Chain{}, "request_incomplete"
	}
	role := p.Roles[r.Kind]
	if role == "" {
		return "", Chain{}, "role_unresolved"
	}
	for _, repo := range []string{r.Repo, "*"} {
		if c, ok := p.Chains[Scope{repo, role}]; ok {
			return role, c, ""
		}
	}
	return role, p.Derived[role], ""
}

func (c Chain) match(t Target, depth string) (Step, string) {
	var found Step
	for _, s := range c.Steps {
		if !s.Enabled || s.Provider != t.Provider || s.Access != t.Access || s.Model != t.Model || depth != "" && depth != s.Depth {
			continue
		}
		if found.Enabled {
			return Step{}, "target_ambiguous"
		}
		found = s
	}
	if !found.Enabled {
		return Step{}, "target_not_in_policy"
	}
	return found, ""
}

func (p Policy) filter(r Request, s Step) string {
	if !s.Enabled || !s.ProviderEnabled {
		return "provider_off"
	}
	if p.Capable == nil || !p.Capable(r, s) {
		return "below_capability"
	}
	if s.Provider != "claude-tier" || s.Access != "sign_in" {
		classes, reason := r.Corpus, "egress"
		if len(classes) == 0 {
			classes, reason = p.Classes, "corpus_unresolved"
		}
		if len(classes) == 0 || p.Egress == nil {
			return reason
		}
		for _, class := range classes {
			if class == "" {
				return reason
			}
			switch p.Egress(class, s.Provider) {
			case "allow", "allow+log":
			default:
				return reason
			}
		}
	}
	if p.FamilyOK == nil || !p.FamilyOK(r, s) {
		return "same_family"
	}
	return ""
}

func (s Step) shape(r Request, role, platform string) string {
	if s.Path == API7069 {
		if platform == "darwin" {
			return "unsupported_platform"
		}
		if s.Access != "api_key" || len(s.DelegateAccount) != 1 || s.DelegateAccount[0] < 'A' || s.DelegateAccount[0] > 'Z' ||
			!r.D7Eligible || role != "builder" && role != "helper" || r.Profile != "worker-impl" && r.Profile != "lane-impl" {
			return "delegate_shape"
		}
		return ""
	}
	if s.Path == ClaudeFloor {
		if role != "reviewer" && role != "second_reviewer" {
			return "floor_role"
		}
		return ""
	}
	if s.Account == "" || s.AccountKey == "" {
		return "unprovisioned"
	}
	if !s.Active {
		return "account_disabled"
	}
	if (s.Path == Subscription || s.Path == Cooldown) && s.Access == "sign_in" ||
		(s.Path == Balance || s.Path == OpenAI) && s.Access == "api_key" {
		return ""
	}
	return "invalid_path"
}

func (st *State) health(s Step, now int64) string {
	h := st.Health[s.Account]
	if h.Checked > now || now-h.Checked > 3600 || h.State == "" {
		return "auth_unknown"
	}
	if h.State != "ok" {
		return "auth_" + h.State
	}
	if s.Access == "sign_in" && h.Identity != s.AccountKey {
		return "identity_mismatch"
	}
	return ""
}

type Skip struct {
	Position int
	Reason   string
}

type Decision struct {
	Verdict  Verdict
	Reason   string
	Warnings []string
	Skipped  []Skip
	Target   Target
	Launch   bool
}

func (d Decision) Token() string {
	switch d.Verdict {
	case Admit, Warn:
		if d.Launch {
			return "PROCEED"
		}
	case SkipBank, SkipFleet:
		return string(d.Verdict)
	}
	return "NO-LAUNCH"
}

func deny(v Verdict, reason string) Decision { return Decision{Verdict: v, Reason: reason} }

type evaluation struct {
	Decision
	holds    []Hold
	lifetime int64
}

func reject(reason string) evaluation { return evaluation{Decision: deny(SkipBank, reason)} }
func (r Reading) fresh(now, age int64) bool {
	return r.State == OK && r.Observed <= now && now-r.Observed <= age && (r.Reset == 0 || now < r.Reset)
}

func (st *State) balance(p Policy, s Step, now int64) bool {
	k := s.key(Credit)
	r, l := st.Readings[k], p.limits(k)
	return r.fresh(now, l.MaxAge) && !math.IsInf(r.Remaining, 0) && r.Remaining >= *l.Floor
}

func (st *State) evaluate(p Policy, s Step, role string, now int64, write bool) evaluation {
	cd := st.Readings[s.key(Reactive)]
	if (s.RequireNoCooldown || s.Path == Cooldown || s.Path == OpenAI) && now < cd.CooldownUntil {
		return reject("cooling")
	}
	if s.Path == Subscription {
		return st.percent(p, s, role, now, write)
	}
	w := Credit
	switch s.Path {
	case Balance:
		if !st.balance(p, s, now) {
			return reject("credit")
		}
	case OpenAI:
		if !st.CreditOK[s.Account] {
			return reject("ledger")
		}
	case Cooldown:
		w = Reactive
		if s.Bank != "coderabbit" && s.Bank != "coderabbit-cli" && cd.State != OK && cd.State != Cooling {
			return reject("unknown")
		}
	default:
		return reject("invalid_path")
	}
	est, ok := p.estimate(s, Window{Name: w}, role)
	if !ok {
		return reject("estimate")
	}
	return evaluation{Decision: Decision{Verdict: Admit, Launch: true, Target: s.Target}, lifetime: est.MaxJob}
}

func (st *State) percent(p Policy, s Step, role string, now int64, write bool) evaluation {
	out := evaluation{Decision: Decision{Verdict: Admit, Launch: true, Target: s.Target}}
	var unknown []string
	var five, weekly bool
	for _, w := range s.Windows {
		if w.Model != "" && w.Model != s.Model {
			continue
		}
		k := s.key(w.Name)
		est, ok := p.estimate(s, w, role)
		if !ok {
			return reject("estimate")
		}
		out.lifetime = max(out.lifetime, est.MaxJob)
		r := st.Readings[k]
		if r.State == Mismatched {
			return evaluation{Decision: deny(Refuse, "identity_mismatch")}
		}
		if r.State == Unsupported && w.Optional {
			continue
		}
		if !r.fresh(now, p.limits(k).MaxAge) || r.Reset == 0 {
			unknown = append(unknown, w.Name+" unknown")
			continue
		}
		five = five || w.Name == FiveHour
		weekly = weekly || w.Name == Weekly
		ceiling := p.ceiling(s, k, now)
		latch := Latch{k, r.Reset, ceiling}
		_, latched := st.Latches[latch]
		if r.UsedCP >= ceiling && !latched && write {
			st.Latches[latch] = now
		}
		existing := r.UsedCP + st.reserved(k)
		if latched || r.UsedCP >= ceiling || existing >= ceiling || existing+est.CP > ceiling {
			return reject(w.Name)
		}
		out.holds = append(out.holds, Hold{Key: k, Epoch: r.Reset, CP: est.CP, EstimateEvent: est.Event})
	}
	if out.lifetime == 0 {
		return reject("no_windows")
	}
	if s.Bank == "claude" && !five && weekly {
		k := s.key(Weekly)
		current := st.Readings[k]
		low := current.UsedCP
		for _, v := range st.Recent[k] {
			if v.At >= now-3600 && v.At <= now && v.Epoch == current.Reset {
				low = min(low, v.CP)
			}
		}
		if current.UsedCP-low > p.limits(k).BurstCP {
			if !p.lifted(k, now) {
				return reject("burst")
			}
			out.Warnings = append(out.Warnings, "burst")
		}
	}
	if len(out.holds) == 0 && len(unknown) == 0 {
		unknown = append(unknown, "bank unknown")
	}
	if len(unknown) > 0 && (!defaults[s.Bank].Use || s.OnUnknown != "" && s.OnUnknown != "use") {
		return reject("unknown")
	}
	out.Warnings = append(out.Warnings, unknown...)
	if len(out.Warnings) > 0 {
		out.Verdict = Warn
	}
	return out
}

func (st *State) reserved(k Key) int {
	total := 0
	for _, job := range st.Jobs {
		for _, h := range job.Holds {
			if h.Key == k && h.Reason == "" {
				total += h.CP
			}
		}
	}
	return total
}
