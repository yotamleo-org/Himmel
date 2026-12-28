package replay

import (
	"encoding/json"
	"fmt"
	"math"
	"strconv"
	"strings"
)

// GoDecider is the Go-only decision seam. The Go route engine is not linked
// behind it; ReferenceGo is the offline reference.
type GoDecider interface {
	Decide(input json.RawMessage) (string, error)
}

// ReferenceGo maps the named fact of a case to the outcome the design gives it.
type ReferenceGo struct{}

var factOutcome = map[string]string{
	"reuse_id_other_fingerprint": "CONFLICT-REUSE",
	"control_state_unverified":   "LOCKED",
	"store_write_lock_timeout":   "BUSY",
	"no_provisioned_account":     "UNPROVISIONED",
	"delegating_launcher":        "DELEGATE",
	"attempt_claimed_by_other":   "ALREADY-CLAIMED",
	"delegation_past_expiry":     "DELEGATION-EXPIRED",
	"provider_refused_start":     "provider_refused",
	"target_not_resolvable":      "target_unresolved",
	"delegation_still_open":      "delegation_open",
	"request_missing_field":      "request_incomplete",
	"role_not_in_chain":          "role_unresolved",
	"target_absent_from_policy":  "target_not_in_policy",
	"target_matches_two_steps":   "target_ambiguous",
	"refusal_matches_two_accts":  "account_refusal_ambiguous",
	"chain_ends_at_claude_floor": "CLAUDE-FLOOR",
	"when_exhausted_ask":         "ASK",
	"handoff_by_non_owner":       "NOT-OWNER",
	"handoff_repeated":           "ALREADY-HANDED-OFF",
	"binding_row_missing":        "binding_unavailable",
	"binding_row_differs":        "binding_mismatch",
	"policy_ref_moved":           "policy_changed",
	"receipt_differs":            "receipt_mismatch",
	"process_identity_differs":   "identity_mismatch",
}

type goInput struct {
	Fact    string   `json:"fact"`
	Holds   []string `json:"holds"`
	Parts   []string `json:"parts"`
	Limit   string   `json:"limit"`
	Windows []struct {
		State string `json:"state"`
	} `json:"windows"`
}

// centi parses a decimal with at most two places into hundredths, exactly.
func centi(s string) (int64, error) {
	whole, frac, _ := strings.Cut(s, ".")
	if len(frac) > 2 || strings.ContainsAny(s, "+-") {
		return 0, fmt.Errorf("replay: %q is not an unsigned value with at most two decimals", s)
	}
	frac += strings.Repeat("0", 2-len(frac))
	w, err := strconv.ParseInt(whole, 10, 64)
	if err != nil {
		return 0, err
	}
	f, err := strconv.ParseInt(frac, 10, 64)
	if err != nil {
		return 0, err
	}
	if w > (math.MaxInt64-f)/100 {
		return 0, fmt.Errorf("replay: amount exceeds centipoint range")
	}
	return w*100 + f, nil
}

// Decide implements GoDecider.
func (ReferenceGo) Decide(raw json.RawMessage) (string, error) {
	var in goInput
	if err := json.Unmarshal(raw, &in); err != nil {
		return "", err
	}
	switch in.Fact {
	case "admit_holds":
		if len(in.Holds) == 0 {
			return "ADMIT-ZERO-HOLD", nil
		}
		return "ADMIT-HELD", nil
	case "windows":
		unknown := false
		for _, w := range in.Windows {
			if w.State == "failed" {
				return "WINDOW-FAILED", nil
			}
			unknown = unknown || w.State == "unknown"
		}
		if unknown {
			return "WINDOW-UNKNOWN", nil
		}
		return "WINDOW-OK", nil
	case "sum_cp":
		var sum int64
		for _, p := range in.Parts {
			c, err := centi(p)
			if err != nil {
				return "", err
			}
			if c > math.MaxInt64-sum {
				return "", fmt.Errorf("replay: sum exceeds centipoint range")
			}
			sum += c
		}
		lim, err := centi(in.Limit)
		if err != nil {
			return "", err
		}
		if sum <= lim {
			return "ADMIT", nil
		}
		return "REFUSE", nil
	}
	if out, ok := factOutcome[in.Fact]; ok {
		return out, nil
	}
	return "", fmt.Errorf("replay: no reference outcome for fact %q", in.Fact)
}
