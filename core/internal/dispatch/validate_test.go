package dispatch

import (
	"fmt"
	"testing"
)

func TestValidateRefusesUnknownTierAndMode(t *testing.T) {
	const registry = `{"guards":[{"id":"a","tier":%q,"defaultMode":%q,"allowedModes":["enforce"%s]}]}`
	for _, tier := range []string{"hard", "workflow"} {
		if err := Validate(fmt.Appendf(nil, registry, tier, "enforce", "")); err != nil {
			t.Fatalf("a complete %s registry is refused: %v", tier, err)
		}
	}
	for name, raw := range map[string][]byte{
		"unknown tier":         fmt.Appendf(nil, registry, "other", "enforce", ""),
		"unknown allowed mode": fmt.Appendf(nil, registry, "hard", "enforce", `,"loud"`),
		"unknown default mode": fmt.Appendf(nil, registry, "hard", "loud", ""),
	} {
		if Validate(raw) == nil {
			t.Errorf("a registry with an %s is accepted", name)
		}
	}
}
