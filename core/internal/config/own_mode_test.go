package config

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

var modeQuery = regexp.MustCompile(`workflow_guard_enabled ([a-z_]+)`)

func TestOwnModeListMatchesTheShippedRegistry(t *testing.T) {
	const root = "../../../"
	raw, err := os.ReadFile(root + "scripts/guardrails/guards.json")
	if err != nil {
		t.Fatal(err)
	}
	registry, err := DecodeRegistry(raw)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]bool{}
	for _, g := range registry.Guards {
		if g.Tier != TierWorkflow || !hookScript(g.Script) {
			continue
		}
		body, err := os.ReadFile(filepath.Join(root, "scripts", "hooks", g.Script))
		if os.IsNotExist(err) {
			body, err = os.ReadFile(filepath.Join(root, "marketplace", "plugins", "himmel-ops", "hooks", g.Script))
		}
		if err != nil {
			t.Fatal(err)
		}
		key := ""
		if m := modeQuery.FindSubmatch(body); m != nil {
			key = string(m[1])
		}
		if key != g.LegacyKey {
			t.Errorf("%s asks for the mode of %q, the registry names %q", g.Script, key, g.LegacyKey)
		}
		if key != "" {
			want[g.Script] = true
		}
		if ReadsOwnMode(g.Script) != (key != "") {
			t.Errorf("%s: listed %v, asks for its mode %v", g.Script, ReadsOwnMode(g.Script), key != "")
		}
	}
	if len(want) == 0 || len(ownMode) != len(want) {
		t.Errorf("listed %v, the registry's scripts give %v", ownMode, want)
	}
}
