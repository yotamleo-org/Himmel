package cli

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"himmel/core/internal/integrity"
)

// repin writes the pin file anew, here and in the made-up session record.
func (p *pinnedTrial) repin() {
	p.t.Helper()
	old, err := os.ReadFile(p.pin)
	if err != nil {
		p.t.Fatal(err)
	}
	body := p.pinBody()
	p.write(p.pin, body)
	path := filepath.Join(p.home, ".claude", "himmel", "hook-integrity", "s1.json")
	record, err := os.ReadFile(path)
	if err != nil {
		p.t.Fatal(err)
	}
	if err := os.Remove(path); err != nil {
		p.t.Fatal(err)
	}
	p.write(path, strings.Replace(string(record), integrity.GitBlobSHA1(old), integrity.GitBlobSHA1([]byte(body)), 1))
}

// A made-up check at each position kills the program, ends with 1 or hangs,
// in a pinned chain that allows the call and in one whose last check refuses.
func TestReportFaultAtEachPosition(t *testing.T) {
	const size = 4
	scripts := map[string]string{
		"kills":   "kill -9 \"$PPID\"\n",
		"crashes": "exit 1\n",
		"hangs":   "trap '' TERM INT HUP\nsleep 60 &\nprintf '%s\\n' \"$$\" \"$!\" >\"$PIDS\"\nwait\nsleep 60\n",
		"refuse":  "echo no >&2\nexit 2\n",
	}
	for i := range size {
		scripts[fmt.Sprintf("quiet%d", i)] = "exit 0\n"
	}
	chain := func(at int, bad string, refuses bool) (names, ran []string) {
		for i := range size {
			name, word := fmt.Sprintf("quiet%d", i), "ran "
			if i == at {
				name, word = bad, "fault "
			}
			names, ran = append(names, name), append(ran, word+name+".sh")
		}
		if refuses {
			names, ran = append(names, "refuse"), append(ran, "ran refuse.sh", "deny refuse.sh")
		}
		return names, ran
	}
	names, _ := chain(-1, "", false)
	p := newPinned(t, scripts, names, `,"timeout_ms":5000`)
	for at := range size {
		for _, bad := range []string{"kills", "crashes", "hangs"} {
			for _, refuses := range []bool{false, true} {
				label := fmt.Sprintf("%s at %d, a refusal after it: %v", bad, at, refuses)
				names, ran := chain(at, bad, refuses)
				limit := `,"timeout_ms":5000`
				if bad == "hangs" {
					limit = `,"timeout_ms":1000`
				}
				p.write(p.index, pinnedIndex(names, limit))
				p.write(p.list, strings.Join(names, ".sh\n")+".sh\n")
				p.repin()
				report, pids := filepath.Join(t.TempDir(), "report"), filepath.Join(t.TempDir(), "pids")
				a := p.finish(p.command("PreToolUse", p.index, report, "PIDS="+pids), report)
				switch {
				case bad == "kills":
					if a.rc != -1 || a.report != nil || a.out != "" {
						t.Errorf("%s: exit %d report %q stdout %q, want a killed program without an answer", label, a.rc, a.report, a.out)
					}
				case bad == "crashes" && refuses:
					p.want(label, a, 42, ran...)
				default:
					p.want(label, a, 44)
				}
				if bad == "hangs" {
					gone(t, pids)
				}
			}
		}
	}
}
