package config

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestShippedWatchdogs(t *testing.T) {
	raw, err := os.ReadFile("../../../scripts/guardrails/guards.json")
	if err != nil {
		t.Fatal(err)
	}
	registry, err := DecodeRegistry(raw)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, g := range registry.Guards {
		if g.Role != "watchdog" {
			continue
		}
		got = append(got, g.ID)
		if g.MustRun {
			t.Errorf("watchdog %s is mustRun", g.ID)
		}
	}
	slices.Sort(got)
	want := []string{"auto-arm-on-cap", "auto-arm-on-subagent-cap"}
	if !slices.Equal(got, want) {
		t.Errorf("watchdogs %v, want %v", got, want)
	}
}

func TestDecodesShippedContracts(t *testing.T) {
	raw, err := os.ReadFile("../../../scripts/guardrails/guards.json")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = DecodeRegistry(raw); err != nil {
		t.Fatal(err)
	}
	records, err := filepath.Glob("../../../scripts/himmel/fixtures/engine-record/*.json")
	if err != nil || len(records) == 0 {
		t.Fatal(records, err)
	}
	for _, path := range records {
		raw, err = os.ReadFile(path) //nolint:gosec // G304: the repository's own fixtures.
		if err != nil {
			t.Fatal(err)
		}
		if _, err = DecodeEngineRecord(raw); err != nil {
			t.Error(path, err)
		}
	}
}
