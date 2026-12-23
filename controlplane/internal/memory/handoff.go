package memory

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"slices"
	"strings"
)

// Handoff is the guardrail slot in a note's frontmatter (A.6 P7). It is
// advisory: it changes no enforcement and never authorises a ticket create.
type Handoff struct {
	State, Ticket, PromptDigest, BodySHA256, ClaimedAt, SendingAt string
}

// parseHandoff returns nil for an absent slot and an error for a bad one.
func parseHandoff(rules ruleTable, fields map[string]field) (*Handoff, error) {
	f, ok := fields["guardrail"]
	if !ok {
		return nil, nil
	}
	required, ok := rules.States[f.sub["state"]]
	if !ok {
		return nil, fmt.Errorf("unknown state %q", f.sub["state"])
	}
	for _, key := range required {
		if f.sub[key] == "" {
			return nil, fmt.Errorf("state %s needs %s", f.sub["state"], key)
		}
	}
	for _, key := range []string{"prompt_digest", "body_sha256"} {
		if v := f.sub[key]; v != "" {
			if b, err := hex.DecodeString(v); err != nil || len(b) != sha256.Size {
				return nil, fmt.Errorf("%s is not a SHA-256", key)
			}
		}
	}
	return &Handoff{
		State: f.sub["state"], Ticket: f.sub["ticket"], PromptDigest: f.sub["prompt_digest"],
		BodySHA256: f.sub["body_sha256"], ClaimedAt: f.sub["claimed_at"], SendingAt: f.sub["sending_at"],
	}, nil
}

// Transition reports whether the slot may move between two states; "" is the
// empty slot.
func Transition(from, to string) error {
	rules, err := loadRules(rulesJSON)
	if err != nil {
		return err
	}
	a, b := from, to
	if a == "" {
		a = none
	}
	if b == "" {
		b = none
	}
	if !slices.Contains(rules.Transitions[a], b) {
		return fmt.Errorf("hand-off cannot move from %s to %s", a, b)
	}
	return nil
}

// Open reports whether the note's suggestion is still open. An edited body
// re-opens a ticketed or dismissed one; a claim in flight stays closed.
func (h *Handoff) Open(body string) bool {
	if h == nil {
		return true
	}
	if h.State != "ticket" && h.State != "dismissed" {
		return false
	}
	return !strings.EqualFold(h.BodySHA256, fmt.Sprintf("%x", sha256.Sum256([]byte(body))))
}
