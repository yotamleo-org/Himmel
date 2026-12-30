package cli

import (
	"path/filepath"
	"strings"
	"testing"
)

func TestReportFinishedCheckIsNoFault(t *testing.T) {
	const (
		changes = "echo '# more' >>\"$0\"\n"
		cleans  = "rm -rf \"$REPORT_DIR\"\n"
		allow   = "echo '" + note + "'\nexit 0\n"
		refuse  = "echo 'no, because' >&2\nexit 2\n"
	)
	tr := newTrial(t, map[string]string{
		"quiet":         "exit 0\n",
		"changes-allow": changes + allow, "changes-refuse": changes + refuse, "changes-crash": changes + "exit 3\n",
		"cleans-allow": cleans + allow, "cleans-refuse": cleans + refuse,
	})
	call := func(checks ...string) (answer, string) {
		report := filepath.Join(t.TempDir(), "reports", "report")
		tr.write(report, "")
		a := tr.finish(tr.command("PostToolUse", tr.index("PostToolUse", checks...), report, "REPORT_DIR="+filepath.Dir(report)), report)
		return a, report
	}
	for _, late := range []string{"changes", "cleans"} {
		allowed, refused := late+"-allow", late+"-refuse"
		a, _ := call(check("quiet"), check(allowed))
		if late == "changes" {
			tr.want(late+", then 0", a, 44)
		} else {
			tr.want(late+", then 0", a, 0, "ran quiet.sh", "ran "+allowed+".sh", "allow")
			if strings.Count(a.out, "a note") != 1 {
				t.Errorf("%s: the text arrives once: %q", allowed, a.out)
			}
		}
		a, _ = call(check(refused), check("quiet"))
		tr.want(late+", then 2", a, 42, "ran "+refused+".sh", "deny "+refused+".sh")
		if strings.Count(a.err, "no, because") != 1 {
			t.Errorf("%s: the text arrives once: %q", refused, a.err)
		}
	}

	tr.write(tr.script("changes-allow"), changes+allow)
	a, _ := call(check("changes-allow"), check("quiet"))
	tr.want("a check that is not the last one still faults", a, 44)
	a, _ = call(check("changes-crash"))
	tr.want("a check without an answer still faults", a, 44)
}
