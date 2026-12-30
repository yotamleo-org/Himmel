package cli

import (
	"errors"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func gone(t *testing.T, path string) {
	t.Helper()
	pids := lines(path)
	if len(pids) == 0 {
		t.Error("the hanging check did not start")
	}
	for _, text := range pids {
		pid, err := strconv.Atoi(text)
		if err != nil {
			t.Fatal(err)
		}
		until := time.Now().Add(5 * time.Second)
		for !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
			if time.Now().After(until) {
				t.Errorf("process %d is left", pid)
				break
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
}

func TestReportEndsAHangingCheck(t *testing.T) {
	tr := newTrial(t, map[string]string{
		"hang":  "trap '' TERM INT HUP\nsleep 60 &\nprintf '%s\\n' \"$$\" \"$!\" >\"$PIDS\"\nwait\nsleep 60\n",
		"pause": "sleep 0.3\n",
		"quiet": "exit 0\n",
		"late":  "sleep 1.5\necho '" + note + "'\n",
	}, func(r map[string]map[string]any) { r["hang"]["mustRun"] = true })
	call := func(label string, checks ...string) answer {
		t.Helper()
		report, pids := filepath.Join(t.TempDir(), "report"), filepath.Join(t.TempDir(), "pids")
		a := tr.finish(tr.command("PostToolUse", tr.index("PostToolUse", checks...), report, "PIDS="+pids), report)
		if strings.Contains(strings.Join(checks, ""), "hang") {
			tr.want(label, a, 44)
			gone(t, pids)
			t.Logf("%s: %d ms", label, a.took.Milliseconds())
		}
		return a
	}
	within := func(label string, took, limit time.Duration) {
		t.Helper()
		if took >= limit {
			t.Errorf("%s: ended after %v, want less than %v", label, took, limit)
		}
	}
	within("500 ms", call("500 ms", check("hang", `,"timeout_ms":500`)).took, time.Second)
	within("200 ms", call("200 ms", check("hang", `,"timeout_ms":200`)).took, 700*time.Millisecond)
	within("the time in ms wins", call("the time in ms wins", check("hang", `,"timeout_ms":500,"timeout_s":30`)).took, time.Second)
	chain := call("a chain has the longest time of its checks in all", check("pause", `,"timeout_ms":800`), check("hang", `,"timeout_ms":800`))
	within("a chain", chain.took, 1300*time.Millisecond)

	a := call("a longer time in ms", check("late", `,"timeout_ms":20000,"timeout_s":1`))
	tr.want("a longer time in ms", a, 0, "ran late.sh", "allow")
	for _, bad := range []string{`,"timeout_ms":-1`, `,"timeout_ms":600001`, `,"timeout_ms":1.5`, `,"timeout_ms":"500"`} {
		tr.want("index with "+bad, call("bad", check("quiet", bad)), 44)
	}
}
