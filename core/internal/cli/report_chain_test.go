package cli

import (
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestReportEndsInTime(t *testing.T) {
	tr := newTrial(t, map[string]string{
		"hang":  "trap '' TERM INT HUP\nsleep 60 &\nprintf '%s\\n' \"$$\" \"$!\" >\"$PIDS\"\nwait\nsleep 60\n",
		"pause": "sleep 2\n",
	}, func(r map[string]map[string]any) { r["hang"]["mustRun"], r["hang"]["timeoutS"] = true, 13 })
	tr.run("Stop", tr.index("Stop", check("pause"))) // the first start of a new program file is slow
	calls := []struct {
		label, event string
		checks       []string
	}{
		{"a chain with no time written", "PreToolUse", []string{check("pause"), check("hang")}},
		{"a chain with a longer time written", "PostToolUse", []string{check("pause"), check("hang", `,"timeout_ms":13000`)}},
		{"one check with a longer time written", "Stop", []string{check("hang", `,"timeout_ms":13000`)}},
		{"one check with no time written", "SessionEnd", []string{check("hang")}},
	}
	answers, pids := make([]answer, len(calls)), make([]string, len(calls))
	var wg sync.WaitGroup
	for i, c := range calls {
		report := filepath.Join(t.TempDir(), "report")
		pids[i] = filepath.Join(t.TempDir(), "pids")
		cmd := tr.command(c.event, tr.index(c.event, c.checks...), report, "PIDS="+pids[i])
		wg.Add(1)
		go func() { defer wg.Done(); answers[i] = tr.finish(cmd, report) }()
	}
	wg.Wait()
	for i, c := range calls {
		tr.want(c.label, answers[i], 44)
		gone(t, pids[i])
		t.Logf("%s: %d ms", c.label, answers[i].took.Milliseconds())
		if took := answers[i].took; took < 9400*time.Millisecond || took >= 10*time.Second {
			t.Errorf("%s: ended after %v, want 9.5 s", c.label, took)
		}
	}
}
