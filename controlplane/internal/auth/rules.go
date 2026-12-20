package auth

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"fmt"
	"time"
)

//go:embed rules.json
var defaultRules []byte

// Rules is the behaviour table the package runs on.
type Rules struct {
	// MaxOAuthPerProvider is 0 or 1. OR-3 forbids pooling sign-ins.
	MaxOAuthPerProvider int `json:"max_oauth_per_provider"`
	HealthMaxAgeS       int `json:"health_max_age_s"`
	OrphanSweepS        int `json:"orphan_sweep_s"`
	// KeyRunners names the runners that may receive an API key (C.3).
	KeyRunners   []string                  `json:"key_runners"`
	HealthStates map[HealthState]StateRule `json:"health_states"`
}

// StateRule says how one health state reads and whether it admits work.
type StateRule struct {
	Rollup Rollup `json:"rollup"`
	Usable bool   `json:"usable"`
}

// DefaultRules returns the embedded table.
func DefaultRules() (Rules, error) { return ParseRules(defaultRules) }

// ParseRules decodes and validates a rules table.
func ParseRules(b []byte) (Rules, error) {
	var r Rules
	d := json.NewDecoder(bytes.NewReader(b))
	d.DisallowUnknownFields()
	if err := d.Decode(&r); err != nil {
		return Rules{}, fmt.Errorf("auth rules: %w", err)
	}
	if r.MaxOAuthPerProvider < 0 || r.MaxOAuthPerProvider > 1 {
		return Rules{}, fmt.Errorf("auth rules: max_oauth_per_provider must be 0 or 1, got %d", r.MaxOAuthPerProvider)
	}
	for s, sr := range r.HealthStates {
		switch sr.Rollup {
		case RollupOK, RollupDegraded, RollupExpired, RollupRevoked, RollupUnconfigured:
		default:
			return Rules{}, fmt.Errorf("auth rules: state %q has unknown rollup %q", s, sr.Rollup)
		}
	}
	return r, nil
}

func (r Rules) healthMaxAge() time.Duration { return time.Duration(r.HealthMaxAgeS) * time.Second }
func (r Rules) orphanAge() time.Duration    { return time.Duration(r.OrphanSweepS) * time.Second }
