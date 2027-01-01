package cli

import (
	"path/filepath"
	"strings"
	"testing"
)

// A check that changes its directory and sources a file by a bare path: the
// program does not decide, and today's command refuses without running it.
func TestSourcedBarePathRunsNowhere(t *testing.T) {
	tr := newTrial(t, map[string]string{
		"moved": "echo moved.sh >>\"$SEEN\"\ncd \"$(dirname \"$0\")/sub\" || exit 1\n. ./env\n",
	})
	tr.write(filepath.Join(tr.dir, "scripts", "hooks", "sub", "env"), "true\n")
	index := tr.index("PreToolUse", check("moved"))

	now, then := filepath.Join(t.TempDir(), "program"), filepath.Join(t.TempDir(), "today")
	got := tr.run("PreToolUse", index, "SEEN="+now)
	tr.want("the program", got, ExitFault)
	if !strings.Contains(got.err, "unresolved source statement") || lines(now) != nil {
		t.Errorf("the program ran %q and says %q", lines(now), got.err)
	}
	want, err := tr.today(bothRow{names: []string{"moved"}, input: payload("PreToolUse")}, then)
	if err != nil {
		t.Fatal(err)
	}
	if want.rc != 2 || !strings.Contains(want.err, "unresolved source statement") || lines(then) != nil {
		t.Errorf("today: exit %d, ran %q, stderr %q", want.rc, lines(then), want.err)
	}
}
