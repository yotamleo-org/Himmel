package cli

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The reported run compares every check of the entry before the first starts.
func TestReportDamagedChainRunsNothing(t *testing.T) {
	seen := "echo \"$0\" >>\"$SEEN\"\n"
	p := newPinned(t, map[string]string{"one": seen, "two": seen}, []string{"one", "two"})
	p.write(p.script("two"), seen+"# changed\n")
	ran, report := filepath.Join(t.TempDir(), "seen"), filepath.Join(t.TempDir(), "report")
	a := p.finish(p.command("PreToolUse", p.index, report, "SEEN="+ran), report)
	p.want("a later check changed", a, 44)
	if got := lines(ran); got != nil {
		t.Errorf("checks of a damaged chain ran: %q", got)
	}
}

// A call whose input never ends is answered within the entry's deadline.
func TestHookOpenInputEnds(t *testing.T) {
	dir := project(t)
	home := t.TempDir()
	env := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "CLAUDE_PROJECT_DIR=" + dir,
		"RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS=1500", "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS=500"}
	for event, want := range map[string]int{"PreToolUse": ExitDeny, "PostToolUse": 1} {
		in, open := io.Pipe()
		t.Cleanup(func() { _ = open.Close() })
		var out, errOut bytes.Buffer
		done := make(chan int, 1)
		start := time.Now()
		go func() {
			done <- RunHook([]string{"--harness", "claude", "--event", event, "--chain", "scripts/hooks/wf.sh"},
				HookIO{LoginHome: home, Stdin: in, Stdout: &out, Stderr: &errOut, Env: env, Start: start})
		}()
		select {
		case rc := <-done:
			took := time.Since(start)
			if rc != want || took < 900*time.Millisecond || !strings.Contains(errOut.String(), "did not end") {
				t.Errorf("%s: exit %d after %v, %q", event, rc, took, errOut.String())
			}
		case <-time.After(6 * time.Second):
			t.Fatalf("%s: an open input holds the program", event)
		}
	}
}
