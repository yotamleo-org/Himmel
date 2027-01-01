package cli

import (
	"cmp"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"himmel/core/internal/guards/scripttest"
)

var liveChecks = []string{"auto-approve-safe-bash", "block-read-secrets", "block-destructive-commands"}

// liveTrial is a project with this checkout's own scripts, byte for byte, so
// the Go ports stand for them as they do in a real one.
func liveTrial(t *testing.T) *trial {
	t.Helper()
	tr := newTrial(t, nil)
	scripts := filepath.Join(tr.dir, "scripts")
	if err := os.RemoveAll(scripts); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"guardrails", "harnesses", "hooks", "lib"} {
		if err := os.CopyFS(filepath.Join(scripts, name), os.DirFS(filepath.Join("..", "..", "..", "scripts", name))); err != nil {
			t.Fatal(err)
		}
	}
	return tr
}

// answeredBy gives how often each live check was answered in Go and by its script.
func (tr *trial) answeredBy() map[string][2]int64 {
	count := map[string][2]int64{}
	for _, name := range liveChecks {
		var n [2]int64
		for i, how := range []string{"go", "bash"} {
			if st, err := os.Stat(filepath.Join(tr.home, ".himmel", "log", "ported", name+".sh."+how)); err == nil {
				n[i] = st.Size()
			}
		}
		count[name] = n
	}
	return count
}

func (tr *trial) liveIndex(name string, more ...string) string {
	checks := make([]string, len(liveChecks))
	for i, c := range liveChecks {
		checks[i] = check(c, more...)
	}
	path := filepath.Join(tr.home, name+".json")
	tr.write(path, `{"format":1,"groups":[{"id":"entry","event":"PreToolUse","members":[`+strings.Join(checks, ",")+`]}]}`)
	tr.pin(path, checks)
	return path
}

var programLate = regexp.MustCompile(`^himmel hook: [a-z-]+\.sh: (?:no answer within [0-9]+ ms \(ETIMEDOUT\)|no time was left for it)\n$`)

// Today's runner says the same words when a check wrote too much. Only its own
// record of the calls it gave up names the cause.
func todayRanOut(record string) bool {
	body, _ := os.ReadFile(record)
	return (strings.Contains(string(body), `"reason":"ETIMEDOUT"`) || strings.Contains(string(body), `"reason":"ENTRY_DEADLINE"`)) && !strings.Contains(string(body), `"reason":"ENOBUFS"`)
}

// After a check that may be left out runs late, today's runner goes on with the
// next one. What that one does still counts: a fault, or the wrong verdict.
func wrongBesidesTime(a answer, refuse bool) bool {
	late := false
	for line := range strings.Lines(a.err) {
		if !strings.HasPrefix(line, "run-hook-with-bash: ") {
			continue
		}
		if !strings.Contains(line, "did not evaluate this call") && !strings.Contains(line, "was left no safe window") {
			return true
		}
		late = late || strings.HasPrefix(line, "run-hook-with-bash: DENY ")
	}
	if late || refuse {
		return a.rc != 2
	}
	return a.rc != 0 && a.rc != 1
}

func TestOnlyRunningOutOfTimeIsNoAnswer(t *testing.T) {
	record := filepath.Join(t.TempDir(), "record")
	if todayRanOut(record) {
		t.Error("today's runner: no record, and yet out of time")
	}
	for cause, want := range map[string]bool{"ENOBUFS": false, "ETIMEDOUT": true, "ENTRY_DEADLINE": true} {
		if err := os.WriteFile(record, []byte(`{"action":"deny","elapsed":45006,"reason":"`+cause+`"}`+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if todayRanOut(record) != want {
			t.Errorf("today's runner, %s: ran out of time %v, want %v", cause, !want, want)
		}
	}
	skip := "run-hook-with-bash: SKIP auto-approve-safe-bash.sh (budget=45000ms elapsed=45006ms) — guard did not evaluate this call.\n"
	for _, c := range []struct {
		said          string
		rc            int
		refuse, wrong bool
	}{
		{skip, 1, false, false},
		{skip, 2, true, false},
		{skip, 2, false, true},
		{skip, 1, true, true},
		{skip, -1, false, true},
		{skip, -1, true, true},
		{skip + "run-hook-with-bash: DENY block-read-secrets.sh (rc=1) — must-run guard crashed instead of deciding; failing closed.\n", 2, true, true},
		{"run-hook-with-bash: DENY block-read-secrets.sh (budget=45000ms elapsed=45006ms) — must-run guard did not evaluate this call; failing closed.\n", 2, false, false},
		{"run-hook-with-bash: DENY block-read-secrets.sh (entry deadline exhausted) — must-run guard was left no safe window before the entry deadline; failing closed.\n", 2, false, false},
	} {
		if wrongBesidesTime(answer{rc: c.rc, err: c.said}, c.refuse) != c.wrong {
			t.Errorf("today %d %q, a refusal wanted %v: wrong besides the time %v, want %v", c.rc, c.said, c.refuse, !c.wrong, c.wrong)
		}
	}
	for said, want := range map[string]bool{
		"himmel hook: block-read-secrets.sh: no answer within 9461 ms (ETIMEDOUT)\n":       true,
		"himmel hook: block-destructive-commands.sh: no time was left for it\n":            true,
		"himmel hook: block-read-secrets.sh: exit 1: curl: no route (ETIMEDOUT)\n":         false,
		"himmel hook: block-read-secrets.sh: no answer within 9461 ms (ENOBUFS)\n":         false,
		"himmel hook: block-read-secrets.sh: no answer within 9461 ms (ETIMEDOUT)\nmore\n": false,
	} {
		if programLate.MatchString(said) != want {
			t.Errorf("the program, %q: ran out of time %v, want %v", said, !want, want)
		}
	}
}

// Today's runner starts the three scripts. The program answers in Go where it
// can and starts the unchanged script where it can't; its own count says which
// of the two it did, so a row that took the other way is seen. The second list
// has a trigger that nobody compared with the scripts and that no call meets.
func TestBothRunnersWithTheLivePorts(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("today's runner needs node")
	}
	tr := liveTrial(t)
	safe := filepath.Join(tr.home, ".himmel", "secrets")
	tr.write(filepath.Join(safe, "x"), "x\n")
	index := tr.liveIndex("live")
	missed := tr.liveIndex("missed", `,"when":{"programs":["absent"]}`)
	tr.git("add", ".")
	tr.git("commit", "-qm", "the scripts of this checkout")
	recorded(tr)

	rows := append(scripttest.ManyFolders(t, filepath.Join(tr.home, "many"), safe),
		scripttest.FolderCase{Command: "ls -la", InGo: true},
		scripttest.FolderCase{Command: "git status --short | head -5", InGo: true},
		scripttest.FolderCase{Command: "cat .env", Refuse: true},
		scripttest.FolderCase{Command: "cat " + safe + "/x", Refuse: true},
		scripttest.FolderCase{Command: "rm -rf /", Refuse: true},
		scripttest.FolderCase{Command: "git push --force origin main", InGo: true, Refuse: true},
		scripttest.FolderCase{Command: "git reset --hard", InGo: true, Refuse: true},
	)
	total := map[string][2]int64{}
	_, noShfmt := exec.LookPath("shfmt")
	for _, c := range rows {
		if noShfmt != nil && strings.HasPrefix(c.Command, "for ") {
			t.Logf("left out, today's runner needs shfmt for a loop: %.120q", c.Command)
			continue
		}
		dir := cmp.Or(c.Dir, tr.dir)
		input, err := json.Marshal(map[string]any{
			"session_id": "s1", "hook_event_name": "PreToolUse", "cwd": dir,
			"tool_name": "Bash", "tool_input": map[string]string{"command": c.Command},
		})
		if err != nil {
			t.Fatal(err)
		}
		record := filepath.Join(t.TempDir(), "record")
		want, err := tr.today(bothRow{names: liveChecks, input: string(input), env: append([]string{"RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=45000", "RUN_HOOK_CHAIN_SKIP_LOG=" + record}, c.Env...), dir: dir}, "")
		if err != nil {
			t.Errorf("%.200q: %v", c.Command, err)
			continue
		}
		if todayRanOut(record) {
			if wrongBesidesTime(want, c.Refuse) {
				t.Errorf("%.200q: today %d %q, want a refusal %v", c.Command, want.rc, want.err, c.Refuse)
			}
			t.Logf("today's runner had no answer in time, so nothing to compare: %.120q", c.Command)
			continue
		}
		if (want.rc == 2) != c.Refuse || want.rc != 0 && want.rc != 2 {
			t.Errorf("%.200q: today %d %q, want a refusal %v", c.Command, want.rc, want.err, c.Refuse)
		}
		for _, path := range []string{index, missed} {
			before := tr.answeredBy()
			report := filepath.Join(t.TempDir(), "report")
			cmd := tr.command("PreToolUse", path, report, c.Env...)
			cmd.Dir, cmd.Stdin = dir, strings.NewReader(string(input))
			got := tr.finish(cmd, report)
			if got.rc == ExitFault && programLate.MatchString(got.err) {
				t.Logf("no answer in time, so today's runner decides: %.120q", c.Command)
				continue
			}
			if got.rc != map[int]int{0: 0, 2: ExitDeny}[want.rc] || got.out != want.out || got.err != want.err {
				t.Errorf("%.200q: %d %q %q\n today %d %q %q", c.Command, got.rc, got.out, got.err, want.rc, want.out, want.err)
			}
			after := tr.answeredBy()
			var way []string
			for _, name := range liveChecks {
				inGo, inBash := after[name][0]-before[name][0], after[name][1]-before[name][1]
				total[name] = [2]int64{total[name][0] + inGo, total[name][1] + inBash}
				if ran := slices.Contains(got.report, "ran "+name+".sh"); ran != (inGo+inBash == 1) || !ran && got.rc == 0 {
					t.Errorf("%.200q: %s ran %v, in Go %d, by its script %d", c.Command, name, ran, inGo, inBash)
				}
				if name == "block-read-secrets" && (inGo == 1) != c.InGo {
					t.Errorf("%.200q: the secrets check answered in Go %v, want %v", c.Command, inGo == 1, c.InGo)
				}
				way = append(way, map[int64]string{0: "-", 1: "Go", 2: "script"}[inGo+2*inBash])
			}
			t.Logf("today %d, program %d, answered by %v: %.120q", want.rc, got.rc, way, c.Command)
		}
	}
	for _, name := range liveChecks {
		n := total[name]
		t.Logf("%s: in Go %d, by its script %d", name, n[0], n[1])
		if n[0] == 0 {
			t.Errorf("%s never answered in Go", name)
		}
		if name == "block-read-secrets" && n[1] == 0 {
			t.Errorf("%s never answered by its script", name)
		}
	}
}
