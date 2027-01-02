package cli

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const grantHelper = `[ -e "$GRANT" ] || exit 0
rm "$GRANT"
case "$AFTER" in
kill) kill -9 $$ ;;
one) exit 1 ;;
hang) exec sleep 20 ;;
esac
echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"granted once"}}'
`

func TestReportFaultAndTheGrant(t *testing.T) {
	const grantCheck = "approval-grant-check"
	tr := newTrial(t, map[string]string{
		"quiet": "exit 0\n", "crash": "exit 3\n", "refuse": "echo no >&2\nexit 2\n", "changed": "exit 0\n",
		grantCheck: grantHelper,
	})
	recorded(tr)
	tr.write(tr.script("changed"), "exit 0 # changed\n")
	grant := filepath.Join(t.TempDir(), "grant")
	marks := "AFK_GRANT_DIR=" + t.TempDir()
	const look = `,"look_for_approval":true`
	left := func() bool {
		_, err := os.Lstat(grant)
		return err == nil
	}
	for _, c := range []struct {
		label  string
		checks []string
		after  string
		rc     int
		report []string
		kept   bool
	}{
		{"no fault", []string{"quiet", grantCheck}, "", 0, []string{"ran quiet.sh", "ran approval-grant-check.sh", "allow"}, false},
		{"a crash before it", []string{"crash", grantCheck}, "", 44, nil, true},
		{"a changed check before it", []string{"changed", "quiet", grantCheck}, "", 44, nil, true},
		{"a crash before it and a refusal after it", []string{"crash", grantCheck, "refuse"}, "", 42, []string{"fault crash.sh", "ran refuse.sh", "deny refuse.sh"}, true},
		{"a crash after it", []string{"quiet", grantCheck, "crash"}, "", 44, nil, false},
		{"a refusal after it", []string{grantCheck, "refuse"}, "", 42, []string{"ran approval-grant-check.sh", "ran refuse.sh", "deny refuse.sh"}, false},
		{"it is killed", []string{"quiet", grantCheck}, "kill", 44, nil, false},
		{"it ends with 1", []string{"quiet", grantCheck}, "one", 44, nil, false},
		{"it hangs", []string{"quiet", grantCheck}, "hang", 44, nil, false},
	} {
		tr.write(grant, "")
		var checks []string
		for _, name := range c.checks {
			more := `,"timeout_ms":3000`
			if name == grantCheck {
				more += look
			}
			checks = append(checks, check(name, more))
		}
		a := tr.run("PreToolUse", tr.index("PreToolUse", checks...), "GRANT="+grant, "AFTER="+c.after, marks)
		tr.want(c.label, a, c.rc, c.report...)
		if left() != c.kept {
			t.Errorf("%s: the grant is left: %v, want %v", c.label, left(), c.kept)
		}
		if strings.Contains(a.out, "granted once") != (c.rc == 0) {
			t.Errorf("%s: stdout %q", c.label, a.out)
		}
		// Today's chain, which runs after a fault, has the whole grant or none, and never a refusal.
		if c.rc == 44 {
			again := tr.run("PreToolUse", tr.index("PreToolUse", check("quiet"), check(grantCheck, look)), "GRANT="+grant, marks)
			tr.want(c.label+": the chain after it", again, 0, "ran quiet.sh", "ran approval-grant-check.sh", "allow")
			if strings.Contains(again.out, "granted once") != c.kept {
				t.Errorf("%s: the chain after it answers %q", c.label, again.out)
			}
		}
	}
}

func TestReportHandsAGoOnlyCheckBack(t *testing.T) {
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n", "refuse": "echo no >&2\nexit 2\n"})
	recorded(tr)
	a := tr.run("PostToolUse", tr.index("PostToolUse", check("quiet"), check("refuse", `,"go_only":true`)))
	tr.want("a check that has no Go answer", a, ExitHandedBack)
	if a.out != "" || a.err != "" {
		t.Errorf("it said %q and %q", a.out, a.err)
	}
}

func TestReportACheckThatSpeaksOnceNeedsGoOnly(t *testing.T) {
	const once = "peer-taint-mark"
	tr := newTrial(t, map[string]string{once: "exit 0\n"})
	recorded(tr)
	tr.want("without the mark", tr.run("PostToolUse", tr.index("PostToolUse", check(once))), ExitFault)
	tr.want("with the mark", tr.run("PostToolUse", tr.index("PostToolUse", check(once, `,"go_only":true`))), ExitHandedBack)
}
