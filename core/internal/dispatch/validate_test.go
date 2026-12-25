package dispatch

import (
	"fmt"
	"testing"
)

func TestValidateRefusesUnknownTierAndMode(t *testing.T) {
	const registry = `{"guards":[{"id":"a","tier":%q,"defaultMode":"enforce","allowedModes":["enforce"%s]}]}`
	if err := Validate(fmt.Appendf(nil, registry, "hard", "")); err != nil {
		t.Fatalf("a complete registry is refused: %v", err)
	}
	for name, raw := range map[string][]byte{
		"unknown tier": fmt.Appendf(nil, registry, "other", ""),
		"unknown mode": fmt.Appendf(nil, registry, "hard", `,"loud"`),
	} {
		if Validate(raw) == nil {
			t.Errorf("a registry with an %s is accepted", name)
		}
	}
}
