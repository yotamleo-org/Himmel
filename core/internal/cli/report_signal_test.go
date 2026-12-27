package cli

import (
	"bytes"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

const endsWithin = 200 * time.Millisecond

func appears(t *testing.T, what string, ready func() bool) {
	t.Helper()
	for until := time.Now().Add(30 * time.Second); !ready(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(until) {
			t.Fatalf("%s did not come", what)
		}
	}
}

func signalled(t *testing.T, cmd *exec.Cmd, report string, sig syscall.Signal, ready func() bool) answer {
	t.Helper()
	var out, errOut bytes.Buffer
	if cmd.Stdout == nil {
		cmd.Stdout = &out
	}
	cmd.Stderr = &errOut
	cmd.WaitDelay = 5 * time.Second
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cmd.Process.Kill() }()
	appears(t, "the moment for the signal", ready)
	start := time.Now()
	if err := cmd.Process.Signal(sig); err != nil {
		t.Fatal(err)
	}
	state, err := cmd.Process.Wait()
	took := time.Since(start)
	if err != nil {
		t.Fatal(err)
	}
	_ = cmd.Wait()
	if took >= endsWithin {
		t.Errorf("%v: ended after %v, want less than %v", sig, took, endsWithin)
	}
	return answer{rc: state.ExitCode(), out: out.String(), err: errOut.String(), took: took, report: lines(report)}
}

func endLeft(pids string) {
	for _, pid := range lines(pids) {
		_ = exec.Command("kill", "-9", pid).Run()
	}
}

const (
	sleeps   = "sleep 60 &\nprintf '%s\\n' \"$$\" \"$!\" >\"$PIDS.new\"\nmv \"$PIDS.new\" \"$PIDS\"\nwait\nsleep 60\n"
	stubborn = "trap '' TERM INT HUP\n" + sleeps
)

func TestReportSignalEndsTheRunningCheck(t *testing.T) {
	tr := newTrial(t, map[string]string{"sleeps": sleeps, "stubborn": stubborn, "next": "echo ran >\"$NEXT\"\n"})
	call := func(name string, sig syscall.Signal) {
		t.Helper()
		dir := t.TempDir()
		report, pids, next := filepath.Join(dir, "report"), filepath.Join(dir, "pids"), filepath.Join(dir, "next")
		tr.write(report, "ran old.sh\nallow\n")
		cmd := tr.command("PostToolUse", tr.index("PostToolUse", check(name), check("next")), report, "PIDS="+pids, "NEXT="+next)
		defer endLeft(pids)
		a := signalled(t, cmd, report, sig, func() bool { return len(lines(pids)) == 2 })
		tr.want(name+", "+sig.String(), a, 44)
		if !strings.Contains(a.err, sig.String()) {
			t.Errorf("the line names the signal: %q", a.err)
		}
		gone(t, pids)
		if lines(next) != nil {
			t.Error("a later check started")
		}
		if entries, _ := os.ReadDir(dir); len(entries) != 1 {
			t.Errorf("the program leaves no file: %v", entries)
		}
		t.Logf("%s, %v: %d ms", name, sig, a.took.Milliseconds())
	}
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP} {
		call("sleeps", sig)
		call("stubborn", sig)
	}
	for range 10 {
		call("stubborn", syscall.SIGTERM)
	}
}

func TestReportSignalBeforeTheFirstCheck(t *testing.T) {
	tr := newTrial(t, map[string]string{"next": "echo ran >\"$NEXT\"\n"})
	report, next := filepath.Join(t.TempDir(), "report"), filepath.Join(t.TempDir(), "next")
	tr.write(report, "ran old.sh\nallow\n")
	cmd := tr.command("PreToolUse", tr.index("PreToolUse", check("next")), report, "NEXT="+next)
	input, write, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _, _ = input.Close(), write.Close() }()
	cmd.Stdin = input
	a := signalled(t, cmd, report, syscall.SIGTERM, func() bool { return lines(report) == nil })
	tr.want("before the first check", a, 44)
	if lines(next) != nil {
		t.Error("a check started")
	}
	t.Logf("before the first check: %d ms", a.took.Milliseconds())
}

// An ended check keeps its number while its output is held, so its child learns
// of the end from the state ps shows, not from kill -0.
func TestReportSignalAfterTheLastCheck(t *testing.T) {
	const (
		waits  = "(while s=$(ps -o stat= -p $$) && [ \"${s#Z}\" = \"$s\" ]; do sleep 0.01; done; echo 0 >\"$PIDS\"; exec sleep 30) &\n"
		allow  = "echo '" + note + "'\n"
		refuse = "echo 'no, because' >&2\nexit 2\n"
	)
	tr := newTrial(t, map[string]string{
		"allow": waits + allow, "refuse": waits + refuse,
		"apart-allow": "set -m\n" + waits + "echo $! >\"$HELPER\"\n" + allow,
		"quiet":       "exit 0\n",
		"long":        "printf '{\"hookSpecificOutput\":{\"hookEventName\":\"PostToolUse\",\"additionalContext\":\"'\nprintf '%0300000d' 0\necho '\"}}'\n",
	})
	call := func(name string, rc int, report ...string) {
		t.Helper()
		dir := t.TempDir()
		path, ended, helper := filepath.Join(dir, "report"), filepath.Join(dir, "ended"), filepath.Join(dir, "helper")
		cmd := tr.command("PostToolUse", tr.index("PostToolUse", check("quiet"), check(name)), path, "PIDS="+ended, "HELPER="+helper)
		defer endLeft(helper)
		a := signalled(t, cmd, path, syscall.SIGTERM, func() bool { return lines(ended) != nil })
		tr.want(name, a, rc, report...)
		if strings.Count(a.out+a.err, "a note")+strings.Count(a.err, "no, because") != 1 {
			t.Errorf("%s: the text arrives once: stdout %q stderr %q", name, a.out, a.err)
		}
		t.Logf("after the last check, %s: %d ms", name, a.took.Milliseconds())
	}
	call("allow", 0, "ran quiet.sh", "ran allow.sh", "allow")
	call("refuse", 42, "ran quiet.sh", "ran refuse.sh", "deny refuse.sh")
	call("apart-allow", 0, "ran quiet.sh", "ran apart-allow.sh", "allow")

	report := filepath.Join(t.TempDir(), "report")
	cmd := tr.command("PostToolUse", tr.index("PostToolUse", check("long")), report)
	unread, write, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = unread.Close() }()
	cmd.Stdout = write
	a := signalled(t, cmd, report, syscall.SIGTERM, func() bool { return slices.Contains(lines(report), "allow") })
	_ = write.Close()
	tr.want("an answer nobody reads", a, 44)
	if part, err := io.ReadAll(unread); err != nil || len(part) >= 300000 {
		t.Errorf("the answer was cut off: %d bytes, %v", len(part), err)
	}
	t.Logf("an answer nobody reads: %d ms", a.took.Milliseconds())
}

func TestSignalWithoutReportEndsTheRunningChecks(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "himmel")
	if out, err := exec.Command("go", "test", "-c", "-o", bin, "../../cmd/himmel").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	dir, home := project(t), t.TempDir()
	pids := filepath.Join(home, "pids")
	if err := os.WriteFile(filepath.Join(dir, "scripts", "hooks", "wf.sh"), []byte(stubborn), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"add", "."}, {"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "fixture"}} {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
	}
	cmd := exec.Command(bin, "hook", "--harness", "claude", "--event", "PreToolUse", "--project", dir, "--chain", "scripts/hooks/wf.sh")
	cmd.Dir = dir
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "TMPDIR=" + t.TempDir(), "CLAUDE_PROJECT_DIR=" + dir, "PIDS=" + pids}
	cmd.Stdin = strings.NewReader(payload("PreToolUse"))
	defer endLeft(pids)
	a := signalled(t, cmd, "", syscall.SIGTERM, func() bool { return len(lines(pids)) == 2 })
	if a.rc != 44 || a.out != "" || strings.Count(a.err, "\n") != 1 {
		t.Errorf("exit %d stdout %q stderr %q", a.rc, a.out, a.err)
	}
	gone(t, pids)
	t.Logf("without a report: %d ms", a.took.Milliseconds())
}
