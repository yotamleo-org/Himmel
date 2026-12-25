package cli

import (
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// recorded makes the record with the script that makes it at session start.
func recorded(tr *trial) string {
	tr.t.Helper()
	recorder, err := filepath.Abs(filepath.Join("..", "..", "..", "scripts", "hooks", "record-hook-integrity.sh"))
	if err != nil {
		tr.t.Fatal(err)
	}
	cmd := exec.Command("/bin/bash", recorder)
	cmd.Dir = tr.dir
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + tr.home, "TMPDIR=" + tr.t.TempDir(), "CLAUDE_PROJECT_DIR=" + tr.dir}
	cmd.Stdin = strings.NewReader(payload("SessionStart"))
	if out, err := cmd.CombinedOutput(); err != nil {
		tr.t.Fatalf("%v %s", err, out)
	}
	dir := filepath.Join(tr.home, ".claude", "himmel", "hook-integrity")
	if state := lines(filepath.Join(dir, "s1.recorder")); len(state) != 1 || state[0] != "done" {
		tr.t.Fatalf("the record was not made: %q", state)
	}
	return dir
}

func contents(t *testing.T, dir string) map[string]string {
	t.Helper()
	found := map[string]string{}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		body, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		found[e.Name()] = string(body)
	}
	return found
}

func TestReportUsesTheSessionRecord(t *testing.T) {
	if _, err := exec.LookPath("jq"); err != nil {
		t.Skip("the recorder needs jq")
	}
	const sources = "HERE=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"\n. \"$HERE/lib/part.sh\"\nexit 0\n"
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n", "sources": sources, "lib/part": "part=1\n", "refuse": "echo no >&2\nexit 2\n"}, func(r map[string]map[string]any) { delete(r, "lib/part") })
	tr.git("update-ref", "refs/remotes/origin/main", "HEAD")
	dir := recorded(tr)
	quiet, sourcing := tr.index("PreToolUse", check("quiet")), tr.index("PostToolUse", check("sources"))
	registry := filepath.Join(tr.dir, "scripts", "guardrails", "guards.json")
	before := contents(t, dir)
	untouched := func() {
		t.Helper()
		if after := contents(t, dir); !reflect.DeepEqual(before, after) {
			t.Errorf("the program writes nothing beside the record: %v", after)
		}
	}
	allow := func(label string) {
		t.Helper()
		tr.want(label, tr.run("PreToolUse", quiet), 0, "ran quiet.sh", "allow")
	}
	undecided := func(label, cause, event, index string) {
		t.Helper()
		a := tr.run(event, index)
		tr.want(label, a, 44)
		if !strings.Contains(a.err, cause) {
			t.Errorf("%s: %q does not name %s", label, a.err, cause)
		}
	}
	for _, c := range []struct{ label, path, cause string }{
		{"a changed check", tr.script("quiet"), "quiet.sh"},
		{"changed guard data", registry, "guards.json"},
	} {
		body, err := os.ReadFile(c.path)
		if err != nil {
			t.Fatal(err)
		}
		tr.write(c.path, string(body)+"\n")
		undecided(c.label, c.cause, "PreToolUse", quiet)
		tr.write(c.path, string(body))
		allow("unchanged again after " + c.label)
	}
	tr.write(tr.script("quiet"), "exit 0 # committed\n")
	tr.git("commit", "-qam", "changed")
	undecided("a check changed and committed before the first call", "quiet.sh", "PreToolUse", quiet)
	tr.write(tr.script("quiet"), "exit 0\n")
	tr.want("a check that sources a file", tr.run("PostToolUse", sourcing), 0, "ran sources.sh", "allow")
	tr.write(tr.script("lib/part"), "part=2\n")
	undecided("a changed sourced file", "part.sh", "PostToolUse", sourcing)
	tr.write(tr.script("lib/part"), "part=1\n")
	extra := filepath.Join(tr.dir, "scripts", "harnesses", "extra.json")
	tr.write(extra, "{}")
	undecided("guard data the record does not know", "extra.json", "PreToolUse", quiet)
	if err := os.Remove(extra); err != nil {
		t.Fatal(err)
	}
	tr.write(tr.script("quiet"), "exit 0 # changed\n")
	untouched()
	both := tr.index("PreToolUse", check("quiet"), check("refuse"))
	before = contents(t, dir)
	tr.want("a refusal wins over a failed file check", tr.run("PreToolUse", both), 42, "ran refuse.sh", "deny refuse.sh")
	untouched()

	quiet = tr.index("PostToolUse", check("quiet"))
	blocking := tr.index("PreToolUse", check("quiet"))
	allow = func(label string) {
		t.Helper()
		tr.want(label, tr.run("PostToolUse", quiet), 0, "ran quiet.sh", "allow")
		undecided(label+", before a call", "no record to compare", "PreToolUse", blocking)
	}
	record, marker := filepath.Join(dir, "s1.json"), filepath.Join(dir, "s1.recorder")
	if err := os.Remove(record); err != nil {
		t.Fatal(err)
	}
	undecided("a record that was made and is gone", "record", "PostToolUse", quiet)
	tr.write(marker, "failed\n")
	undecided("a record that failed, not told yet", "record", "PostToolUse", quiet)
	tr.write(marker, "started\n")
	allow("a record in the making")
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(marker, old, old); err != nil {
		t.Fatal(err)
	}
	undecided("a record that was never finished, not told yet", "record", "PostToolUse", quiet)
	tr.write(filepath.Join(dir, "s1.recorder-notified"), "notified\n")
	allow("a record that failed, and the session knows")
	if err := os.RemoveAll(dir); err != nil {
		t.Fatal(err)
	}
	allow("a session without a record")
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Errorf("no record of its own: %v", err)
	}
}
