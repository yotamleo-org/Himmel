package cli

import (
	"path/filepath"
	"strings"
	"testing"
)

// An answer that allows gets the same answer as today's runner: the program
// gives it only for files that are still those it compared, else it leaves the
// call to today's command. A refusal is given at once.
func TestAllowGetsTheSameAnswerAsTodaysRunner(t *testing.T) {
	const edit = "printf '# since\\n' >>\"$0\"\n"
	for _, c := range []struct {
		label, body string
		names       []string
		rc          int
		report      []string
	}{
		{"last of a chain, as it was", "exit 0\n", []string{"one", "two"}, 0, []string{"ran one.sh", "ran two.sh", "allow"}},
		{"lone, as it was", "exit 0\n", []string{"two"}, 0, []string{"ran two.sh", "allow"}},
		{"last of a chain", edit, []string{"one", "two"}, 44, nil},
		{"lone", edit, []string{"two"}, 44, nil},
		{"a refusal", edit + "echo no >&2\nexit 2\n", []string{"two"}, ExitDeny, []string{"ran two.sh", "deny two.sh"}},
	} {
		tr := newTrial(t, map[string]string{"one": "exit 0\n", "two": c.body})
		checks := make([]string, len(c.names))
		for i, name := range c.names {
			checks[i] = check(name)
		}
		got := tr.run("PreToolUse", tr.index("PreToolUse", checks...))
		tr.want(c.label, got, c.rc, c.report...)
		if c.rc == 44 && !strings.Contains(got.err, "scripts/hooks/two.sh changed while the check ran") {
			t.Errorf("%s: the cause %q", c.label, got.err)
		}

		script := newTrial(t, map[string]string{"one": "exit 0\n", "two": c.body})
		script.vouch()
		today, err := script.today(bothRow{names: c.names, alone: len(c.names) == 1, input: payload("PreToolUse")}, filepath.Join(t.TempDir(), "seen"))
		if err != nil {
			t.Fatal(err)
		}
		changed := strings.Contains(today.err, "scripts/hooks/two.sh changed while the check ran")
		if (today.rc != 0) != (c.rc != 0) || changed != (c.rc == 44) {
			t.Errorf("%s: today exit %d, %q", c.label, today.rc, today.err)
		}
	}
}
