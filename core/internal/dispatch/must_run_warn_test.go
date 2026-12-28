package dispatch

import "testing"

func TestMustRunCheckInWarnModeRefusesWhenItCannotAnswer(t *testing.T) {
	checkOutcomes(t, []outcome{
		{"crash", mustModeReader, "exit 7\n", "warn", false, true, "exited rc=7"},
		{"killed", mustModeReader, "kill -KILL $$\n", "warn", false, true, "signal killed"},
		{"out of time", mustModeReader, "sleep 5\n", "warn", false, true, "800ms window"},
		{"its own no", mustModeReader, "echo no >&2; exit 2\n", "warn", false, false, "would deny (warn mode)"},
		{"crash, not must-run", modeReader, "exit 7\n", "warn", false, false, "exited rc=7"},
		{"out of time, not must-run", modeReader, "sleep 5\n", "warn", false, false, "800ms window"},
	})
}
