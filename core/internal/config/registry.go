// Package config resolves guard modes and directional policy limits.
package config

import (
	"encoding/json"
	"fmt"
	"math"
	"slices"
	"strings"
)

const (
	ModeOff     = "off"
	ModeWarn    = "warn"
	ModeEnforce = "enforce"

	TierHard     = "hard"
	TierWorkflow = "workflow"
)

var modes = []string{ModeOff, ModeWarn, ModeEnforce}

// Invalid values rank below off.
func rank(v any) int {
	s, ok := v.(string)
	if !ok {
		return -1
	}
	return slices.Index(modes, s)
}

type Guard struct {
	Trigger string `json:"trigger"`
	// Order is keyed by wiring group id, Group by wiring table id.
	Order        map[string]int      `json:"order"`
	Group        map[string][]string `json:"group"`
	Module       string              `json:"module"`
	TimeoutS     int                 `json:"timeoutS"`
	ID           string              `json:"id"`
	Tier         string              `json:"tier"`
	Role         string              `json:"role"`
	MustRun      bool                `json:"mustRun"`
	DefaultMode  string              `json:"defaultMode"`
	AllowedModes []string            `json:"allowedModes"`
	Harnesses    []string            `json:"harnesses"`
	EnvBypass    []string            `json:"envBypass"`
	Script       string              `json:"script"`
	LegacyKey    string              `json:"legacyKey,omitempty"`
}

func (g Guard) allows(v any) bool {
	s, ok := v.(string)
	return ok && slices.Contains(g.AllowedModes, s)
}

type LimitSpec struct {
	Type         string   `json:"type"`
	Default      any      `json:"default"`
	ZeroDisables bool     `json:"zeroDisables"`
	Max          *float64 `json:"max"`
	Direction    string   `json:"direction"`
}

type Registry struct {
	Guards []Guard               `json:"guards"`
	Limits map[string]*LimitSpec `json:"limits"`
}

func DecodeRegistry(data []byte) (*Registry, error) {
	var r Registry
	if err := json.Unmarshal(data, &r); err != nil {
		return nil, fmt.Errorf("guard registry: %w", err)
	}
	if len(r.Guards) == 0 {
		return nil, fmt.Errorf("guard registry: no guards array")
	}
	ids, scripts := map[string]bool{}, map[string]bool{}
	for i := range r.Guards {
		g := &r.Guards[i]
		switch {
		case g.ID == "":
			return nil, fmt.Errorf("guard registry: entry %d has no id", i)
		case g.Tier != TierHard && g.Tier != TierWorkflow:
			return nil, fmt.Errorf("guard registry: %s has unknown tier %q", g.ID, g.Tier)
		case g.TimeoutS < 0 || g.TimeoutS > 600 || negative(g.Order):
			return nil, fmt.Errorf("guard registry: invalid bounds for %s", g.ID)
		case !g.allows(ModeEnforce) || !g.allows(g.DefaultMode) || rank(g.DefaultMode) < 0:
			return nil, fmt.Errorf("guard registry: invalid modes for %s", g.ID)
		case ids[g.ID]:
			return nil, fmt.Errorf("guard registry: duplicate id %s", g.ID)
		case hookScript(g.Script) && scripts[g.Script]:
			return nil, fmt.Errorf("guard registry: script %s is named by two guards", g.Script)
		}
		ids[g.ID] = true
		if hookScript(g.Script) {
			scripts[g.Script] = true
		}
	}
	for name, spec := range r.Limits {
		if spec == nil {
			return nil, fmt.Errorf("guard registry: limit %s is null", name)
		}
	}
	return &r, nil
}

// hookScript is a bare hook file name, the one spelling ByScript looks up.
// Builtins and repo paths are shared between guards.
func hookScript(script string) bool {
	return strings.HasSuffix(script, ".sh") && !strings.Contains(script, "/")
}

func negative(order map[string]int) bool {
	for _, n := range order {
		if n < 0 {
			return true
		}
	}
	return false
}

// Wired reports whether the guard may sit in wiring group id. A guard the
// registry places in no group is not constrained.
func (g Guard) Wired(id string) bool {
	for _, ids := range g.Group {
		if slices.Contains(ids, id) {
			return true
		}
	}
	return len(g.Group) == 0
}

func (r *Registry) ByScript(name string) (Guard, bool) {
	for i := range r.Guards {
		if r.Guards[i].Script == name {
			return r.Guards[i], true
		}
	}
	return Guard{}, false
}

func (r *Registry) ByID(id string) (Guard, bool) {
	for i := range r.Guards {
		if r.Guards[i].ID == id {
			return r.Guards[i], true
		}
	}
	return Guard{}, false
}

const maxSafeInteger = 1<<53 - 1

func safeInteger(v any) (float64, bool) {
	f, ok := v.(float64)
	if !ok || math.Trunc(f) != f || math.Abs(f) > maxSafeInteger {
		return 0, false
	}
	return f, true
}

func limitValid(spec *LimitSpec, v any) bool {
	n, ok := safeInteger(v)
	if !ok || !(n > 0 || (n == 0 && spec.ZeroDisables)) {
		return false
	}
	return spec.Max == nil || n <= *spec.Max
}
