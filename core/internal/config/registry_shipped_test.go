package config

import (
	"os"
	"path/filepath"
	"testing"
)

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
