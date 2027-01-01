package cli

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	_ "himmel/core/internal/cleangit"
	"himmel/core/internal/dispatch"
)

var programDir string

func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "himmel-program-")
	if err != nil {
		panic(err)
	}
	programDir = dir
	rc := m.Run()
	_ = os.RemoveAll(dir)
	os.Exit(rc)
}

// The report form never looks at the login home, so the real program is safe here.
var program = sync.OnceValues(func() (string, error) {
	bin := filepath.Join(programDir, "himmel")
	out, err := exec.Command("go", "build", "-o", bin, "../../cmd/himmel").CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("%w: %s", err, out)
	}
	return bin, nil
})

type trial struct {
	t        *testing.T
	dir      string
	home     string
	registry map[string]map[string]any
	pinned   []string
}

type answer struct {
	rc     int
	report []string
	out    string
	err    string
	took   time.Duration
}

func (tr *trial) write(path, body string) {
	tr.t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		tr.t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		tr.t.Fatal(err)
	}
}

func (tr *trial) git(args ...string) {
	tr.t.Helper()
	cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"}, args...)...)
	cmd.Dir = tr.dir
	if out, err := cmd.CombinedOutput(); err != nil {
		tr.t.Fatalf("git %v: %v %s", args, err, out)
	}
}

func newTrial(t *testing.T, scripts map[string]string, edit ...func(registry map[string]map[string]any)) *trial {
	t.Helper()
	tr := &trial{t: t, dir: t.TempDir(), home: t.TempDir(), registry: map[string]map[string]any{}}
	for name, body := range scripts {
		tr.write(tr.script(name), body)
		tr.registry[name] = map[string]any{"id": name, "tier": "hard", "defaultMode": "enforce", "allowedModes": []string{"enforce", "warn", "off"}, "script": name + ".sh"}
	}
	for _, e := range edit {
		e(tr.registry)
	}
	var guards []any
	for _, g := range tr.registry {
		guards = append(guards, g)
	}
	body, err := json.Marshal(map[string]any{"guards": guards})
	if err != nil {
		t.Fatal(err)
	}
	tr.write(filepath.Join(tr.dir, "scripts", "guardrails", "guards.json"), string(body))
	// A checkout holds the table of tool names, as the program does.
	table, err := os.ReadFile(filepath.Join("..", "dispatch", "harness-tool-map.json"))
	if err != nil {
		t.Fatal(err)
	}
	tr.write(filepath.Join(tr.dir, toolTablePath), string(table))
	tr.git("init", "-q")
	tr.git("config", "core.autocrlf", "false")
	tr.git("add", ".")
	tr.git("commit", "-qm", "fixture")
	return tr
}

func (tr *trial) script(name string) string {
	return filepath.Join(tr.dir, "scripts", "hooks", name+".sh")
}

func check(name string, more ...string) string {
	return fmt.Sprintf(`{"guard":%q,"script":"scripts/hooks/%s.sh"%s}`, name, name, strings.Join(more, ""))
}

func (tr *trial) index(event string, checks ...string) string {
	tr.t.Helper()
	blocking := dispatch.IsBlocking(event)
	path := filepath.Join(tr.home, "index-"+event+".json")
	if blocking {
		path = filepath.Join(tr.home, "index-"+strings.ToLower(event)+".json")
	}
	tr.write(path, fmt.Sprintf(`{"format":1,"groups":[{"id":"entry","event":%q,"members":[%s]}]}`, event, strings.Join(checks, ",")))
	if blocking {
		tr.pin(path, checks)
	}
	return path
}

func payload(event string) string {
	return fmt.Sprintf(`{"session_id":"s1","hook_event_name":%q,"tool_name":"Bash","tool_input":{"command":"ls"}}`, event)
}

func (tr *trial) command(event, index, report string, env ...string) *exec.Cmd {
	tr.t.Helper()
	bin, err := program()
	if err != nil {
		tr.t.Fatal(err)
	}
	args := []string{"hook", "--harness", "claude", "--event", event, "--index", index, "--report", report}
	if dispatch.NeedsTimeLeft(event) {
		args = append(args, "--left-ms", "60000")
	}
	cmd := exec.Command(bin, args...)
	cmd.Dir = tr.dir
	cmd.Env = append([]string{"PATH=" + os.Getenv("PATH"), "HOME=" + tr.home, "TMPDIR=" + tr.t.TempDir(), "CLAUDE_PROJECT_DIR=" + tr.dir}, env...)
	cmd.Stdin = strings.NewReader(payload(event))
	return cmd
}

func (tr *trial) finish(cmd *exec.Cmd, report string) answer {
	tr.t.Helper()
	var out, errOut bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errOut
	start := time.Now()
	err := cmd.Run()
	a := answer{out: out.String(), err: errOut.String(), took: time.Since(start), report: lines(report)}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		a.rc = exit.ExitCode()
	} else if err != nil {
		tr.t.Fatal(err)
	}
	return a
}

func (tr *trial) run(event, index string, env ...string) answer {
	tr.t.Helper()
	report := filepath.Join(tr.t.TempDir(), "report")
	return tr.finish(tr.command(event, index, report, env...), report)
}

func lines(path string) []string {
	body, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	return strings.Split(strings.TrimSuffix(string(body), "\n"), "\n")
}

func (tr *trial) want(label string, a answer, rc int, report ...string) {
	tr.t.Helper()
	if a.rc != rc || !slices.Equal(a.report, report) {
		tr.t.Errorf("%s: exit %d report %q, want %d %q (stdout %q stderr %q)", label, a.rc, a.report, rc, report, a.out, a.err)
	}
	whole := json.Valid([]byte(a.out)) && strings.HasPrefix(a.out, "{")
	switch {
	case rc == 44 && (a.out != "" || strings.Count(a.err, "\n") != 1 || !strings.HasSuffix(a.err, "\n")):
		tr.t.Errorf("%s: a fault has no answer and one line of cause: stdout %q stderr %q", label, a.out, a.err)
	case rc == 42 && !whole && (a.out != "" || strings.TrimSpace(a.err) == ""):
		tr.t.Errorf("%s: a refusal has a reason, and nothing or one whole object: stdout %q stderr %q", label, a.out, a.err)
	case rc == 0 && a.out != "" && !whole:
		tr.t.Errorf("%s: an allow has nothing or one whole object: stdout %q", label, a.out)
	}
}

const note = `{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"a note"}}`

func TestReportForm(t *testing.T) {
	tr := newTrial(t, map[string]string{
		"quiet":    "exit 0\n",
		"note":     "echo '" + note + "'\n",
		"heard":    "echo heard >&2\n",
		"refuse":   "echo 'not this one' >&2\nexit 2\n",
		"answer":   `echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"by answer"}}'` + "\n",
		"hangs":    `echo '{"decision":"block","reason":"in time"}'` + "\nexec sleep 20\n",
		"holds":    `echo '{"decision":"block","reason":"in time"}'` + "\nsleep 20 &\n",
		"holds-2":  "echo 'not this one' >&2\nsleep 20 &\nexit 2\n",
		"crash":    "echo 'broken' >&2\nexit 3\n",
		"killed":   "kill -9 $$\n",
		"slow":     "exec sleep 20\n",
		"changed":  "exit 0\n",
		"vanished": "exit 0\n",
	})
	recorded(tr)
	tr.write(tr.script("changed"), "exit 0 # changed\n")
	if err := os.Remove(tr.script("vanished")); err != nil {
		t.Fatal(err)
	}
	const pre, post = "PreToolUse", "PostToolUse"
	for _, c := range []struct {
		label, event string
		checks       []string
		rc           int
		report       []string
		out, err     string
	}{
		{"allowed", pre, []string{check("quiet")}, 0, []string{"ran quiet.sh", "allow"}, "", ""},
		{"allowed with an answer", post, []string{check("quiet"), check("note")}, 0, []string{"ran quiet.sh", "ran note.sh", "allow"}, "a note", ""},
		{"allowed with a text", post, []string{check("heard")}, 0, []string{"ran heard.sh", "allow"}, "", "heard"},
		{"refused", pre, []string{check("refuse")}, 42, []string{"ran refuse.sh", "deny refuse.sh"}, "", "not this one"},
		{"refused by an answer", pre, []string{check("answer")}, 42, []string{"ran answer.sh", "deny answer.sh"}, "by answer", ""},
		{"refused by an answer in a chain", pre, []string{check("quiet"), check("answer")}, 42, []string{"ran quiet.sh", "ran answer.sh", "deny answer.sh"}, "by answer", "by answer"},
		{"refused by an answer, then hangs", pre, []string{check("hangs", `,"timeout_s":1`), check("quiet")}, 42, []string{"ran hangs.sh", "deny hangs.sh"}, "in time", "in time"},
		{"refused by an answer, and a child holds the output", pre, []string{check("holds", `,"timeout_s":1`), check("quiet")}, 42, []string{"ran holds.sh", "deny holds.sh"}, "in time", "in time"},
		{"refused by a text, and a child holds the output", pre, []string{check("holds-2", `,"timeout_s":1`), check("quiet")}, 44, nil, "", "holds-2.sh"},
		{"refused after the tool", post, []string{check("refuse")}, 42, []string{"ran refuse.sh", "deny refuse.sh"}, "", "not this one"},
		{"second of three refuses", pre, []string{check("heard"), check("refuse"), check("quiet")}, 42, []string{"ran heard.sh", "ran refuse.sh", "deny refuse.sh"}, "", "not this one"},
		{"second of three crashes", pre, []string{check("quiet"), check("crash"), check("note")}, 44, nil, "", "crash.sh"},
		{"second of three is killed", pre, []string{check("quiet"), check("killed"), check("note")}, 44, nil, "", "killed.sh"},
		{"second of three hangs", pre, []string{check("quiet"), check("slow", `,"timeout_s":1`), check("note")}, 44, nil, "", "slow.sh"},
		{"second of three cannot start", pre, []string{check("quiet"), check("vanished"), check("note")}, 44, nil, "", "vanished.sh"},
		{"a refusal wins over a fault", pre, []string{check("crash"), check("refuse")}, 42, []string{"fault crash.sh", "ran refuse.sh", "deny refuse.sh"}, "", "not this one"},
		{"file check", pre, []string{check("changed")}, 44, nil, "", "changed.sh"},
		{"unknown check", pre, []string{check("quiet"), check("nobody")}, 44, nil, "", "nobody"},
		{"another script than the index says", pre, []string{`{"guard":"quiet","script":"scripts/hooks/heard.sh"}`}, 44, nil, "", "quiet"},
		{"unknown event", "NoSuchEvent", []string{check("quiet")}, 44, nil, "", "NoSuchEvent"},
	} {
		a := tr.run(c.event, tr.index(c.event, c.checks...))
		tr.want(c.label, a, c.rc, c.report...)
		if !strings.Contains(a.out, c.out) || (a.out == "") != (c.out == "") || !strings.Contains(a.err, c.err) {
			t.Errorf("%s: stdout %q stderr %q, want %q and %q in them", c.label, a.out, a.err, c.out, c.err)
		}
	}
	a := tr.run(pre, tr.index(post, check("quiet")))
	tr.want("the index of another event", a, 44)
	a = tr.run(pre, filepath.Join(tr.home, "absent.json"))
	tr.want("no index", a, 44)
}

func TestReportFormInput(t *testing.T) {
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n"})
	index := tr.index("PreToolUse", check("quiet"))
	whole := payload("PreToolUse")
	for _, input := range []string{"", whole[:len(whole)/2], whole[:len(whole)-1], "[]"} {
		report := filepath.Join(t.TempDir(), "report")
		cmd := tr.command("PreToolUse", index, report)
		cmd.Stdin = strings.NewReader(input)
		tr.want(fmt.Sprintf("input %q", input), tr.finish(cmd, report), 44)
	}
	for _, args := range [][]string{{"--report"}, {"--report="}, {"--report", "r", "--chain", "scripts/hooks/quiet.sh"}, {"--report", "r", "--index", index, "--left-ms", "9000", "--nonsense"}} {
		var out, errOut strings.Builder
		rc := RunHook(append([]string{"--harness", "claude", "--event", "PreToolUse"}, args...), HookIO{Stdin: strings.NewReader(whole), Stdout: &out, Stderr: &errOut})
		if rc != 44 || out.String() != "" || strings.Count(errOut.String(), "\n") != 1 {
			t.Errorf("%q: exit %d stdout %q stderr %q", args, rc, out.String(), errOut.String())
		}
	}
}

func TestReportRunsEveryCheck(t *testing.T) {
	seen := "echo \"$0\" >>\"$SEEN\"\n"
	tr := newTrial(t, map[string]string{"off": seen, "module": seen, "trigger": seen, "codex": seen}, func(r map[string]map[string]any) {
		r["off"]["tier"], r["off"]["defaultMode"] = "workflow", "off"
		r["module"]["tier"], r["module"]["module"] = "workflow", "extra"
		r["trigger"]["trigger"] = "terraform"
		r["codex"]["harnesses"] = []string{"codex"}
	})
	tr.write(filepath.Join(tr.home, ".himmel", "config.json"), `{"policy":{"guards":{"off":"off"}}}`)
	tr.write(filepath.Join(tr.dir, ".git", "himmel", "project-id"), "p")
	tr.write(filepath.Join(tr.home, ".himmel", "projects", "p", "policy.json"), fmt.Sprintf(`{"schema":1,"id":"p","paths":[%q],"scope":"project-local","activated":false,"modules":{"extra":false},"modes":{"off":"off"}}`, tr.dir))
	tr.write(filepath.Join(tr.home, ".himmel", "installed"), "ok")
	index := tr.index("PreToolUse", check("off"), check("module"), check("trigger", `,"trigger":"terraform"`), check("codex"))
	report := filepath.Join(t.TempDir(), "report")
	ran := filepath.Join(t.TempDir(), "seen")
	cmd := tr.command("PreToolUse", index, report, "SEEN="+ran)
	cmd.Dir = t.TempDir()
	a := tr.finish(cmd, report)
	tr.want("every check", a, 0, "ran off.sh", "ran module.sh", "ran trigger.sh", "ran codex.sh", "allow")
	if got := lines(ran); len(got) != 4 {
		t.Errorf("the checks that ran: %q", got)
	}
}

func TestReportAsksForNoInstallation(t *testing.T) {
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n", "refuse": "echo no >&2\nexit 2\n"})
	both := func(label string) {
		t.Helper()
		tr.want(label, tr.run("PreToolUse", tr.index("PreToolUse", check("quiet"))), 0, "ran quiet.sh", "allow")
		tr.want(label, tr.run("PreToolUse", tr.index("PreToolUse", check("refuse"))), 42, "ran refuse.sh", "deny refuse.sh")
	}
	both("nothing installed")
	recorded(tr)
	both("nothing installed, with a session record")
	base := filepath.Join(tr.home, ".himmel")
	tr.write(filepath.Join(base, "installed"), "ok")
	both("a mark without a runtime")
	tr.write(filepath.Join(base, "runtime", "store", "v1", "himmel"), "program")
	if err := os.Symlink(filepath.Join(base, "runtime", "store", "v1", "himmel"), filepath.Join(base, "runtime", "active")); err != nil {
		t.Fatal(err)
	}
	both("a mark and a runtime")
	if entries, err := os.ReadDir(base); err != nil || len(entries) != 2 {
		t.Errorf("the program leaves nothing in the home: %v %v", entries, err)
	}
}

func TestReportKeepsTheIndex(t *testing.T) {
	const event = "PostToolUse"
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n"})
	index := tr.index(event, check("quiet"))
	before, err := os.ReadFile(index)
	if err != nil {
		t.Fatal(err)
	}
	report := filepath.Join(tr.home, "report")
	tr.want("beside the index", tr.finish(tr.command(event, index, report), report), 0, "ran quiet.sh", "allow")

	link := filepath.Join(tr.home, "linked")
	if err := os.Link(index, link); err != nil {
		t.Fatal(err)
	}
	relative, err := filepath.Rel(tr.dir, index)
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ name, arg, report string }{
		{"hard link", relative, link},
		{"same path", index, index},
	} {
		cmd := tr.command(event, c.arg, c.report)
		cmd.Dir = filepath.Join(tr.dir, "scripts")
		tr.want(c.name, tr.finish(cmd, c.report), 44, string(before))
		if after, err := os.ReadFile(index); err != nil || !bytes.Equal(after, before) {
			t.Errorf("%s: index after the call: %q, %v, want %q", c.name, after, err, before)
		}
	}
}

func TestReportFile(t *testing.T) {
	tr := newTrial(t, map[string]string{"wait": "echo started >\"$SEEN\"\nexec sleep 20\n", "quiet": "exit 0\n", "refuse": "sleep 0.3\necho no >&2\nexit 2\n"})
	quiet := tr.index("PreToolUse", check("quiet"))
	absent := filepath.Join(t.TempDir(), "absent", "report")
	tr.want("a report in a folder that does not exist", tr.finish(tr.command("PreToolUse", quiet, absent), absent), 44)

	refuse := tr.index("PostToolUse", check("quiet"), check("refuse"))
	dir := t.TempDir()
	first, second := filepath.Join(dir, "first"), filepath.Join(dir, "second")
	a, b := tr.command("PostToolUse", refuse, first), tr.command("PreToolUse", quiet, second)
	var wg sync.WaitGroup
	var one, two answer
	wg.Add(2)
	go func() { defer wg.Done(); one = tr.finish(a, first) }()
	go func() { defer wg.Done(); two = tr.finish(b, second) }()
	wg.Wait()
	tr.want("the first of two calls", one, 42, "ran quiet.sh", "ran refuse.sh", "deny refuse.sh")
	tr.want("the second of two calls", two, 0, "ran quiet.sh", "allow")
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 2 {
		t.Errorf("two reports and nothing else: %v %v", entries, err)
	}

	stopped := filepath.Join(dir, "stopped")
	tr.write(stopped, "ran old.sh\nallow\n")
	seen := filepath.Join(t.TempDir(), "seen")
	cmd := tr.command("Stop", tr.index("Stop", check("quiet"), check("wait")), stopped, "SEEN="+seen)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	for until := time.Now().Add(30 * time.Second); lines(seen) == nil && time.Now().Before(until); {
		time.Sleep(10 * time.Millisecond)
	}
	_ = cmd.Process.Kill()
	_ = cmd.Wait()
	if lines(seen) == nil {
		t.Error("the check never started")
	}
	for _, line := range lines(stopped) {
		if line == "allow" || strings.HasPrefix(line, "deny") {
			t.Errorf("a killed program leaves no last line: %q", lines(stopped))
		}
	}
}
