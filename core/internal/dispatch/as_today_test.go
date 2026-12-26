package dispatch

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

const (
	modeReader     = "block-subagent-park.sh"
	mustModeReader = "block-rogue-claude-schedule.sh"
	modeIgnorer    = "read-clamp.sh"
)

func modeFixture(t *testing.T, bodies map[string]string) *fixture {
	t.Helper()
	f := newFixture(t)
	const workflow = `"tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], `
	f.write("scripts/guardrails/guards.json", strings.Replace(registryJSON, `{"guards": [`, `{"guards": [
 {"id": "reader", `+workflow+`"script": "`+modeReader+`"},
 {"id": "must-reader", "mustRun": true, `+workflow+`"script": "`+mustModeReader+`"},
 {"id": "ignorer", `+workflow+`"script": "`+modeIgnorer+`"},
 {"id": "dog", "tier": "hard", "role": "watchdog", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "dog.sh"},`, 1))
	for name, body := range bodies {
		f.write("scripts/hooks/"+name, body)
	}
	return f
}

func (f *fixture) withModes(source, mode string, o Options) Options {
	f.t.Helper()
	modes := map[string]string{"reader": mode, "must-reader": mode, "ignorer": mode}
	doc, name := map[string]any{"policy": map[string]any{"guards": modes}}, "no-config.json"
	if source == "engine record" {
		doc, name = map[string]any{"schema": 1, "id": "fixture", "activated": true, "scope": "project-local", "modes": modes}, "engine.json"
		o.Config.EnginePath = filepath.Join(f.project, name)
	}
	body, err := json.Marshal(doc)
	if err != nil {
		f.t.Fatal(err)
	}
	f.write(name, string(body))
	return o
}

func TestModeReachesOnlyChecksThatReadIt(t *testing.T) {
	const no = "echo 'the check says no' >&2; exit 2\n"
	for _, source := range []string{"config", "engine record"} {
		for _, c := range []struct {
			member, mode string
			deny         bool
			text         string
		}{
			{modeIgnorer, "off", true, "the check says no"},
			{modeIgnorer, "warn", true, "the check says no"},
			{modeReader, "off", false, ""},
			{modeReader, "warn", false, "would deny (warn mode): the check says no"},
			{modeReader, "enforce", true, "the check says no"},
		} {
			t.Run(source+" "+c.member+" "+c.mode, func(t *testing.T) {
				f := modeFixture(t, map[string]string{modeReader: no, modeIgnorer: no})
				d := f.dispatch(f.withModes(source, c.mode, f.opts("claude", "PreToolUse", c.member)), bashCall("ls"))
				if d.Deny != c.deny || !strings.Contains(d.Stderr, c.text) {
					t.Errorf("deny=%v stderr %q", d.Deny, d.Stderr)
				}
			})
		}
	}
}
