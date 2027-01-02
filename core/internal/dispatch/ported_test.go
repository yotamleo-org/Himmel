package dispatch

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/integrity"
	"himmel/core/internal/shell"
)

func TestPortedChecksOfAnEntryReadTheCommandOnce(t *testing.T) {
	var lines []*shell.Line
	answer := func(in guards.Input, _ string) (guards.Decision, error) {
		lines = append(lines, in.Line())
		return guards.Decision{}, nil
	}
	p := newPortTrial(t, 5000, answer)
	ports["second.sh"] = ports["ported.sh"]
	p.write("scripts/hooks/second.sh", "exit 0\n")
	p.chain = append(p.chain, "second.sh")
	p.record()
	if e, err := p.run(); err != nil || e.Deny {
		t.Fatalf("%+v, %v", e, err)
	}
	if len(lines) != 2 || lines[0].Unsure != "" || lines[0] != lines[1] {
		t.Errorf("two checks, two readings: %v", lines)
	}
}

// The fault log names the check that faulted, not the one that ran after it.
func TestFaultNamesItsOwnCheck(t *testing.T) {
	var p *portTrial
	p = newPortTrial(t, 5000, func(in guards.Input, _ string) (guards.Decision, error) {
		p.write(portLib, "part=2\n")
		return guards.Decision{}, guards.ErrNoAnswer
	})
	p.write("scripts/hooks/second.sh", "exit 0\n")
	p.chain = append(p.chain, "second.sh")
	p.record()
	if _, err := p.run(); err == nil {
		t.Fatal("no fault")
	}
	if name := Running.Load(); name == nil || *name != "ported.sh" {
		t.Errorf("the fault is put on %v", *name)
	}
}

// portTrial is a made-up project with one ported check that reads in one
// library. Its bash file refuses with other words than the Go check.
type portTrial struct {
	t         *testing.T
	dir, home string
	limit     int
	command   string
	cwd       string
	chain     []string
	when      map[string]string
	more      string
}

const (
	portScript = "scripts/hooks/ported.sh"
	portLib    = "scripts/hooks/lib/part.sh"
)

func sumOf(body []byte) string { return fmt.Sprintf("%x", sha256.Sum256(body)) }

func newPortTrial(t *testing.T, limit int, answer func(guards.Input, string) (guards.Decision, error)) *portTrial {
	t.Helper()
	p := &portTrial{t: t, dir: t.TempDir(), home: t.TempDir(), limit: limit, command: "ls", chain: []string{"ported.sh"}}
	p.cwd = p.dir
	p.write(portScript, ". \"${BASH_SOURCE[0]%/*}/lib/part.sh\"\necho from bash >&2\nexit 2\n")
	p.write(portLib, "part=1\n")
	p.write(wrapperRel, "exit 0\n")
	p.write("scripts/hooks/lib/harness-tool-map.json", string(toolMapRaw))
	p.record()
	var files []guards.PortedFile
	for _, rel := range []string{portScript, portLib} {
		files = append(files, guards.PortedFile{Path: rel, Blob: integrity.GitBlobSHA1(p.read(rel))})
	}
	was := ports
	ports = map[string]port{"ported.sh": {answer: answer, files: files}}
	t.Cleanup(func() { ports = was })
	return p
}

func (p *portTrial) read(rel string) []byte {
	p.t.Helper()
	body, err := os.ReadFile(filepath.Join(p.dir, rel))
	if err != nil {
		p.t.Fatal(err)
	}
	return body
}

func (p *portTrial) write(rel, body string) {
	p.t.Helper()
	path := filepath.Join(p.dir, rel)
	if err := errors.Join(os.MkdirAll(filepath.Dir(path), 0o755), os.WriteFile(path, []byte(body), 0o600)); err != nil {
		p.t.Fatal(err)
	}
}

func (p *portTrial) index() string {
	return filepath.Join(p.dir, "scripts", "himmel", "phase", "chain.json")
}

// record pins the entry and makes today's session record of every file.
func (p *portTrial) record() {
	p.t.Helper()
	var members []string
	list := ""
	for _, name := range p.chain {
		when := ""
		if w := p.when[name]; w != "" {
			when = `,"when":` + w
		}
		members = append(members, fmt.Sprintf(`{"guard":%q,"script":"scripts/hooks/%s","timeout_ms":%d%s%s}`, strings.TrimSuffix(name, ".sh"), name, p.limit, when, p.more))
		list += name + "\n"
	}
	index := fmt.Sprintf(`{"format":1,"groups":[{"id":"entry","event":"PreToolUse","members":[%s]}]}`, strings.Join(members, ","))
	p.write("scripts/himmel/phase/chain.json", index)
	p.write("scripts/himmel/phase/chain.checks", list)
	p.write(pinRel, fmt.Sprintf(pinShell+"\nexport PHASE_PIN_PROGRAM=%064d\nexport PHASE_PIN_WRAPPER=%s\nexport PHASE_PIN_ENTRY='chain %s %s'\n", 0,
		sumOf(p.read(wrapperRel)), sumOf([]byte(index)), sumOf([]byte(list))))
	pins := map[string]string{}
	err := filepath.WalkDir(p.dir, func(path string, d fs.DirEntry, err error) error {
		if err == nil && d.Type().IsRegular() {
			rel := strings.TrimPrefix(path, p.dir+"/")
			pins[rel] = integrity.GitBlobSHA1(p.read(rel))
		}
		return err
	})
	body, jsonErr := json.Marshal(map[string]any{"pins": pins})
	dir := filepath.Join(p.home, ".claude", "himmel", "hook-integrity")
	if err := errors.Join(err, jsonErr, os.MkdirAll(dir, 0o700), os.WriteFile(filepath.Join(dir, "s1.json"), body, 0o600)); err != nil {
		p.t.Fatal(err)
	}
}

func (p *portTrial) run() (Entry, error) {
	return RunEntry(Options{Harness: "claude", Event: "PreToolUse", Project: p.dir, IndexPath: p.index(),
		Env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + p.home}},
		[]byte(`{"session_id":"s1","hook_event_name":"PreToolUse","cwd":"`+p.cwd+`","tool_name":"Bash","tool_input":{"command":"`+p.command+`"}}`))
}

func (p *portTrial) refusedBy(label, words string) {
	p.t.Helper()
	e, err := p.run()
	if err != nil || !e.Deny || e.Stderr != words+"\n" || !slices.Equal(e.Ran, []Ran{{Name: "ported.sh"}}) {
		p.t.Errorf("%s: %+v, %v; want a refusal with %q", label, e, err, words)
	}
}

func (p *portTrial) undecided(label string) {
	p.t.Helper()
	if e, err := p.run(); err == nil {
		p.t.Errorf("%s: %+v; want a fault", label, e)
	}
}

func (p *portTrial) counted(inGo, inBash int64) {
	p.t.Helper()
	for how, want := range map[string]int64{answeredInGo: inGo, handedToBash: inBash} {
		got := int64(0)
		if st, err := os.Stat(portCounter([]string{"HOME=" + p.home}, "ported.sh", how)); err == nil {
			got = st.Size()
		}
		if got != want {
			p.t.Errorf("counted %s %d, want %d", how, got, want)
		}
	}
}

func TestPortedCheckAnswersOnlyForTheComparedFiles(t *testing.T) {
	p := newPortTrial(t, 5000, func(guards.Input, string) (guards.Decision, error) { return guards.Refuse("from Go\n"), nil })
	p.refusedBy("the compared files", "from Go")
	p.counted(1, 0)
	p.command = `rm\u0000 -rf d`
	p.undecided("a zero byte in the command")
	p.command = "ls"
	p.counted(1, 1)
	for _, rel := range []string{portScript, portLib} {
		body := string(p.read(rel))
		p.write(rel, body+"\n")
		p.undecided(rel + " changed, the record not")
		p.record()
		p.refusedBy(rel+" changed with its record", "from bash")
		p.write(rel, body)
		p.record()
	}
	p.counted(1, 3)
	p.refusedBy("the compared files again", "from Go")
	if err := os.Remove(filepath.Join(p.dir, portScript)); err != nil {
		t.Fatal(err)
	}
	p.undecided("no bash file")
	p.counted(2, 3)
}

func TestPortedCheckAnswersForTheSameCode(t *testing.T) {
	p := newPortTrial(t, 5000, func(guards.Input, string) (guards.Decision, error) { return guards.Refuse("from Go\n"), nil })
	check := ports["ported.sh"]
	for i, f := range check.files {
		code, err := shell.CodeSum(p.read(f.Path))
		if err != nil {
			t.Fatal(err)
		}
		check.files[i].Code = code
	}
	for _, rel := range []string{portScript, portLib} {
		body := string(p.read(rel))
		p.write(rel, "# another comment\n"+body)
		p.undecided(rel + " has another comment, the record not")
		p.record()
		p.refusedBy(rel+" has another comment", "from Go")
		p.write(rel, "true\n"+body)
		p.record()
		p.refusedBy(rel+" has another command", "from bash")
		p.write(rel, body)
		p.record()
	}
	p.write(portLib, "part=1 # ) ( \"\n")
	p.record()
	p.refusedBy("a comment of odd signs", "from Go")
}

func TestPortedAllowStandsOnlyForTheComparedFiles(t *testing.T) {
	var edit func()
	p := newPortTrial(t, 5000, func(guards.Input, string) (guards.Decision, error) {
		edit()
		return guards.Decision{}, nil
	})
	edit = func() {}
	if e, err := p.run(); err != nil || e.Deny {
		t.Errorf("the files as they were: %+v, %v", e, err)
	}
	edit = func() { p.write(portLib, "part=2\n") }
	p.undecided(portLib + " written while the check ran")
	p.counted(2, 0)
}

func TestPortedCheckThatFailsDecidesNothing(t *testing.T) {
	for label, answer := range map[string]func(guards.Input, string) (guards.Decision, error){
		"a crash": func(guards.Input, string) (guards.Decision, error) { panic("here") },
		"a crash that the check caught": func(guards.Input, string) (d guards.Decision, err error) {
			defer guards.Recover("ported: ", &d, &err)
			panic("here")
		},
		"an allow with an error":   func(guards.Input, string) (guards.Decision, error) { return guards.Decision{}, errors.New("no") },
		"a refusal without a word": func(guards.Input, string) (guards.Decision, error) { return guards.Decision{Refuse: true}, nil },
	} {
		p := newPortTrial(t, 5000, answer)
		p.undecided(label)
		p.counted(0, 0)
	}
}

func TestPortedRefusalStandsWithoutItsAuditRow(t *testing.T) {
	seen := filepath.Join(t.TempDir(), "seen")
	refuse := func(guards.Input, string) (guards.Decision, error) {
		d := guards.Refuse("from Go\n")
		d.Attempt = &guards.Attempt{Action: "denied-rm", File: "a file", Session: "s 1"}
		return d, nil
	}
	for label, body := range map[string]string{
		"written": "printf '%s|' \"$CLAUDE_SESSION_ID\" \"$@\" >'" + seen + "'\necho beside; echo beside >&2\n",
		"failing": "exit 3\n", "hanging": "sleep 30.0714 & sleep 30.0714\n", "missing": "",
	} {
		p := newPortTrial(t, 1500, refuse)
		if body != "" {
			p.write(auditRel, body)
			p.record()
		}
		p.refusedBy(label, "from Go")
	}
	row, err := os.ReadFile(seen)
	if want := fmt.Sprintf("s 1|denied|a file|denied-rm|--script|ported.sh|--pid|%d|", os.Getpid()); err != nil || string(row) != want {
		t.Errorf("the row %q, %v; want %q", row, err, want)
	}
}

func TestPortedRefusalDoesNotRunAnAuditScriptTheRecordDoesNotHold(t *testing.T) {
	for label, recorded := range map[string]bool{"changed": true, "not recorded": false} {
		seen := filepath.Join(t.TempDir(), "seen")
		p := newPortTrial(t, 1500, func(guards.Input, string) (guards.Decision, error) {
			d := guards.Refuse("from Go\n")
			d.Attempt = &guards.Attempt{Action: "denied-rm", File: "a file", Session: "s1"}
			return d, nil
		})
		if recorded {
			p.write(auditRel, "exit 0\n")
			p.record()
		}
		p.write(auditRel, ": >'"+seen+"'\n")
		p.refusedBy(label, "from Go")
		if _, err := os.Stat(seen); !errors.Is(err, fs.ErrNotExist) {
			t.Errorf("%s: the audit script ran: %v", label, err)
		}
	}
}

func TestPortedCheckWithoutAnAnswerDoesNotRunAChangedFile(t *testing.T) {
	ran := filepath.Join(t.TempDir(), "ran")
	var edit func()
	answer := func(guards.Input, string) (guards.Decision, error) {
		edit()
		return guards.Decision{}, guards.ErrNoAnswer
	}
	p := newPortTrial(t, 5000, answer)
	p.write(portScript, ". \"${BASH_SOURCE[0]%/*}/lib/part.sh\"\n: >'"+ran+"'\n")
	p.compared(answer)
	edit = func() { p.write(portLib, "part=2\n") }
	p.undecided(portLib + " written before the bash file ran")
	if _, err := os.Stat(ran); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("the bash file ran: %v", err)
	}
}

func TestPortedCheckEndsWithItsLimit(t *testing.T) {
	const nap = "sleep 30.0713"
	p := newPortTrial(t, 700, func(in guards.Input, _ string) (guards.Decision, error) {
		_, _ = in.Run(exec.Command("sh", "-c", nap+" & "+nap))
		select {}
	})
	start := time.Now()
	p.undecided("a check that hangs")
	if took := time.Since(start); took > 3*time.Second {
		t.Errorf("it took %v", took)
	}
	left := []byte("not looked at")
	for i := 0; i < 20 && len(left) > 0; i++ {
		time.Sleep(50 * time.Millisecond)
		var err error
		left, err = exec.Command("pgrep", "-f", nap).Output()
		if exit := (*exec.ExitError)(nil); err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1) {
			t.Fatalf("pgrep: %v", err)
		}
	}
	if len(left) > 0 {
		t.Errorf("still running: %s", left)
	}
}

func noAnswer(guards.Input, string) (guards.Decision, error) {
	d := guards.Refuse("")
	d.Attempt = &guards.Attempt{Action: "denied-rm", File: "a file", Session: "s1"}
	return d, fmt.Errorf("ported: %w", guards.ErrNoAnswer)
}

// compared puts answer in the table for the bash file as it is now.
func (p *portTrial) compared(answer func(guards.Input, string) (guards.Decision, error)) {
	p.record()
	ports["ported.sh"] = port{answer: answer, files: []guards.PortedFile{{Path: portScript, Blob: integrity.GitBlobSHA1(p.read(portScript))}}}
}

func TestPortedCheckWithoutAnAnswerRunsItsBashFile(t *testing.T) {
	for _, status := range []int{0, 2} {
		p := newPortTrial(t, 5000, noAnswer)
		ran := filepath.Join(t.TempDir(), "ran")
		mark := func(name string) string { return "echo " + name + " >>'" + ran + "'\n" }
		p.write("scripts/hooks/first.sh", mark("first"))
		p.write(portScript, mark("middle")+fmt.Sprintf("echo from bash >&2\nexit %d\n", status))
		p.write("scripts/hooks/last.sh", mark("last"))
		p.write(auditRel, mark("audit"))
		p.chain = []string{"first.sh", "ported.sh", "last.sh"}
		p.compared(noAnswer)
		marks := func() string {
			body, _ := os.ReadFile(ran)
			_ = os.Remove(ran)
			return string(body)
		}
		got, err := p.run()
		gotMarks := marks()
		p.counted(0, 1)
		ports = map[string]port{}
		today, todayErr := p.run()
		if err != nil || todayErr != nil || !reflect.DeepEqual(got, today) {
			t.Errorf("exit %d: %+v, %v; without the port %+v, %v", status, got, err, today, todayErr)
		}
		want := map[int]string{0: "first\nmiddle\nlast\n", 2: "first\nmiddle\n"}[status]
		if got.Deny != (status == 2) || gotMarks != want || marks() != want {
			t.Errorf("exit %d: deny %v, ran %q; want %q", status, got.Deny, gotMarks, want)
		}
	}
}

func TestGoOnlyCheckNeverStartsItsBashFile(t *testing.T) {
	ran := filepath.Join(t.TempDir(), "ran")
	for _, tc := range []struct {
		label  string
		more   string
		answer func(guards.Input, string) (guards.Decision, error)
		stale  bool
		handed bool
		bash   bool
	}{
		{"no answer", `,"go_only":true`, noAnswer, false, true, false},
		{"another file than the compared one", `,"go_only":true`, noAnswer, true, true, false},
		{"an answer", `,"go_only":true`, func(guards.Input, string) (guards.Decision, error) { return guards.Decision{}, nil }, false, false, false},
		{"no answer, not marked", "", noAnswer, false, false, true},
	} {
		_ = os.Remove(ran)
		p := newPortTrial(t, 5000, tc.answer)
		p.more = tc.more
		p.write(portScript, ": >'"+ran+"'\n")
		p.compared(tc.answer)
		if tc.stale {
			ports = map[string]port{}
		}
		_, err := p.run()
		if errors.Is(err, ErrHandedBack) != tc.handed || (err != nil) != tc.handed {
			t.Errorf("%s: %v", tc.label, err)
		}
		if _, err := os.Stat(ran); (err == nil) != tc.bash {
			t.Errorf("%s: the bash file ran: %v, want %v", tc.label, err == nil, tc.bash)
		}
	}
}

func TestAFaultIsNotHiddenByAHandedBackCheck(t *testing.T) {
	p := newPortTrial(t, 5000, noAnswer)
	p.more = `,"go_only":true`
	p.write("scripts/hooks/crash.sh", "exit 3\n")
	p.chain = []string{"crash.sh", "ported.sh"}
	p.record()
	ports["crash.sh"] = port{answer: func(guards.Input, string) (guards.Decision, error) { return guards.Decision{}, errors.New("broken") }, files: []guards.PortedFile{{Path: "scripts/hooks/crash.sh", Blob: integrity.GitBlobSHA1(p.read("scripts/hooks/crash.sh"))}}}
	if _, err := p.run(); err == nil || errors.Is(err, ErrHandedBack) {
		t.Errorf("%v; want the fault of the first check", err)
	}
}

func TestPortedCheckWithoutAnAnswerAndNoBashFile(t *testing.T) {
	p := newPortTrial(t, 5000, noAnswer)
	if err := os.Remove(filepath.Join(p.dir, portScript)); err != nil {
		t.Fatal(err)
	}
	p.undecided("no bash file")
	p = newPortTrial(t, 5000, noAnswer)
	p.compared(func(in guards.Input, _ string) (guards.Decision, error) {
		return guards.Refuse(""), errors.Join(guards.ErrNoAnswer, os.Remove(in.Script))
	})
	p.undecided("the bash file gone while the check ran")
}

func TestPortedCheckWithoutAnAnswerLeavesItsBashFileTheRest(t *testing.T) {
	p := newPortTrial(t, 3000, noAnswer)
	p.write(portScript, "sleep 2\nexit 0\n")
	p.compared(func(guards.Input, string) (guards.Decision, error) {
		time.Sleep(2 * time.Second)
		return guards.Refuse(""), guards.ErrNoAnswer
	})
	p.undecided("2 s in Go and 2 s in bash within 3 s")
	p.counted(0, 1)
}

func TestPortedChecksHaveTheirFiles(t *testing.T) {
	files, names := guards.Ported()
	if len(ports) != len(names) {
		t.Errorf("%d checks in the table, %q in the list", len(ports), names)
	}
	for name, p := range ports {
		if len(p.files) == 0 || p.files[0].Path != "scripts/hooks/"+name || len(files[name]) != len(p.files) {
			t.Errorf("%s: its files are %v", name, p.files)
		}
	}
}
