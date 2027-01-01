package dispatch

import (
	"strings"
	"testing"
)

func TestMustRunCheckInWarnModeRefusesWhenItCannotAnswer(t *testing.T) {
	const no = `echo '{"decision":"block","reason":"no"}'` + "\n"
	checkOutcomes(t, []outcome{
		{"a written no, then killed", mustModeReader, no + "kill -KILL $$\n", "warn", false, true, "signal killed"},
		{"a written no, then killed, not must-run", modeReader, no + "kill -KILL $$\n", "warn", false, true, "signal killed"},
		{"a written no, then out of time", mustModeReader, no + "sleep 5\n", "warn", false, true, "800ms window"},
		{"a written no, then exit 7", mustModeReader, no + "exit 7\n", "warn", false, true, "exited rc=7"},
		{"a written no", mustModeReader, no, "warn", false, false, "would deny (warn mode)"},
		{"a written no, then exit 7, enforced", modeReader, no + "exit 7\n", "enforce", false, true, "no"},
		{"crash", mustModeReader, "exit 7\n", "warn", false, true, "exited rc=7"},
		{"killed", mustModeReader, "kill -KILL $$\n", "warn", false, true, "signal killed"},
		{"out of time", mustModeReader, "sleep 5\n", "warn", false, true, "800ms window"},
		{"its own no", mustModeReader, "echo no >&2; exit 2\n", "warn", false, false, "would deny (warn mode)"},
		{"crash, not must-run", modeReader, "exit 7\n", "warn", false, false, "exited rc=7"},
		{"out of time, not must-run", modeReader, "sleep 5\n", "warn", false, false, "800ms window"},
	})
}

func TestLifecycleSkipsACheckThatFailsAfterItsRefusal(t *testing.T) {
	f := modeFixture(t, map[string]string{modeReader: `echo '{"decision":"block","reason":"no"}'` + "\nexec sleep 5\n"})
	o := f.opts("claude", "SessionStart", modeReader)
	o.Lifecycle = true
	o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=800")
	d := f.dispatch(o, []byte(`{"hook_event_name":"SessionStart"}`))
	if d.Deny || strings.Contains(string(d.Stdout), "block") || !strings.Contains(string(d.Stdout)+d.Stderr, "skipped: ETIMEDOUT") {
		t.Errorf("deny=%v stdout %q stderr %q", d.Deny, d.Stdout, d.Stderr)
	}
}
