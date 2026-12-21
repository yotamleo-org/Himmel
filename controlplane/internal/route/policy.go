package route

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"slices"
)

//go:embed policy.json
var policyJSON []byte

type rules struct {
	StdoutWords      []string            `json:"stdout_words"`
	VerdictWords     map[string]string   `json:"verdict_words"`
	Roles            map[string][]string `json:"roles"`
	CrossFamilyRoles []string            `json:"cross_family_roles"`
	Classes          []string            `json:"classes"`
	Rails            map[string]string   `json:"rails"`
	Delegation       struct {
		Roles        []string `json:"roles"`
		Profiles     []string `json:"profiles"`
		RefusedFlags []string `json:"refused_flags"`
	} `json:"delegation"`
	Seconds struct {
		Handoff         int64 `json:"handoff"`
		AdmitWait       int64 `json:"admit_wait"`
		RecoveryGrace   int64 `json:"recovery_grace"`
		RetryMemory     int64 `json:"retry_memory"`
		HealthMaxAge    int64 `json:"health_max_age"`
		DefaultLifetime int64 `json:"default_lifetime"`
	} `json:"seconds"`
	MinFamilies int `json:"min_families"`
}

// noLaunch is the word of every verdict the table does not name.
const noLaunch = "NO-LAUNCH"

var table = loadRules()

func loadRules() rules {
	var r rules
	d := json.NewDecoder(bytes.NewReader(policyJSON))
	d.DisallowUnknownFields()
	if err := d.Decode(&r); err != nil {
		panic("route: policy.json: " + err.Error())
	}
	if len(r.StdoutWords) != 4 || !slices.Contains(r.StdoutWords, noLaunch) {
		panic("route: policy.json must name the four stdout words")
	}
	for _, word := range r.VerdictWords {
		if !slices.Contains(r.StdoutWords, word) {
			panic("route: policy.json maps a verdict to " + word)
		}
	}
	s := r.Seconds
	if min(s.Handoff, s.AdmitWait, s.RecoveryGrace, s.RetryMemory, s.HealthMaxAge, s.DefaultLifetime) <= 0 ||
		len(r.Classes) == 0 || r.MinFamilies < 1 {
		panic("route: policy.json needs every timing, the classes and min_families")
	}
	seen := map[string]bool{}
	for _, kinds := range r.Roles {
		for _, kind := range kinds {
			if seen[kind] {
				panic("route: policy.json lists a kind under two roles: " + kind)
			}
			seen[kind] = true
		}
	}
	return r
}

func (r rules) word(verdict string) string {
	if w, ok := r.VerdictWords[verdict]; ok {
		return w
	}
	return noLaunch
}

func (r rules) role(kind string) string {
	for role, kinds := range r.Roles {
		if slices.Contains(kinds, kind) {
			return role
		}
	}
	return ""
}

// rail is the admission path of a step; "" means the table knows none.
func (r rules) rail(s Step) string {
	if s.Kind == "claude_floor" {
		return "claude_floor"
	}
	return r.Rails[s.Provider+":"+s.Access]
}

// capable refuses a floor or a model class the table does not rank.
func (r rules) capable(class, floor string) bool {
	if floor == "" {
		return true
	}
	need := slices.Index(r.Classes, floor)
	return need >= 0 && slices.Index(r.Classes, class) >= need
}

func (r rules) delegable(q Request, role string) bool {
	d := r.Delegation
	return slices.Contains(d.Roles, role) && slices.Contains(d.Profiles, q.Profile) &&
		!slices.ContainsFunc(q.Flags, func(f string) bool { return slices.Contains(d.RefusedFlags, f) })
}
