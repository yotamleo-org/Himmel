package memory

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"errors"
	"io"
	"slices"
)

//go:embed lint_rules.json
var rulesJSON []byte

// none names the empty hand-off slot in the transitions table.
const none = "none"

type ruleTable struct {
	Required    []string            `json:"required"`
	States      map[string][]string `json:"states"`
	Kinds       []string            `json:"kinds"`
	Transitions map[string][]string `json:"transitions"`
}

// loadRules refuses a table with a missing, empty or inconsistent entry, so a
// damaged table can never read as "nothing to report".
func loadRules(data []byte) (ruleTable, error) {
	var t ruleTable
	d := json.NewDecoder(bytes.NewReader(data))
	d.DisallowUnknownFields()
	if err := d.Decode(&t); err != nil {
		return ruleTable{}, err
	}
	if _, err := d.Token(); err != io.EOF {
		return ruleTable{}, errors.New("lint rules: data after the table")
	}
	blank := func(list []string) bool { return len(list) == 0 || slices.Contains(list, "") }
	if blank(t.Required) || blank(t.Kinds) || len(t.States) == 0 {
		return ruleTable{}, errors.New("lint rules: missing or empty entry")
	}
	for state, keys := range t.States {
		if state == "" || state == none || blank(keys) || blank(t.Transitions[state]) {
			return ruleTable{}, errors.New("lint rules: incomplete state " + state)
		}
	}
	for from, next := range t.Transitions {
		for _, state := range append([]string{from}, next...) {
			if _, ok := t.States[state]; !ok && state != none {
				return ruleTable{}, errors.New("lint rules: unknown state " + state)
			}
		}
	}
	if blank(t.Transitions[none]) {
		return ruleTable{}, errors.New("lint rules: empty slot has no transition")
	}
	return t, nil
}
