package cli

import (
	"bytes"
	"cmp"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// bothRow is one chain that today's runner and the program both run.
type bothRow struct {
	label  string
	event  string
	names  []string
	input  string
	env    []string
	denies bool
	index  string
	alone  bool
	dir    string
}

const (
	inPlace  = 3
	bothWays = 3
)

// atEachPlace puts a check first, in the middle and last in a chain.
func atEachPlace(name string, denies bool, others ...string) []bothRow {
	rows := make([]bothRow, inPlace)
	for at := range rows {
		rows[at] = bothRow{label: fmt.Sprintf("%s at %d", name, at+1), names: slices.Insert(slices.Clone(others), at, name), denies: denies}
	}
	return rows
}

// bothRunners gives every chain to today's runner and to the program, and
// compares the exit, both outputs byte for byte and the checks that ran.
func bothRunners(t *testing.T, scripts map[string]string, rows []bothRow) {
	t.Helper()
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("today's runner needs node")
	}
	noted := map[string]string{}
	for name, body := range scripts {
		noted[name] = "echo " + name + ".sh >>\"$SEEN\"\n" + body
	}
	tr := newTrial(t, noted)
	for i := range rows {
		row := &rows[i]
		if row.event == "" {
			row.event = "PreToolUse"
		}
		if row.input == "" {
			row.input = payload(row.event)
		}
		checks := make([]string, len(row.names))
		for j, name := range row.names {
			checks[j] = check(name)
		}
		row.index = filepath.Join(tr.home, fmt.Sprintf("chain-%03d.json", i))
		tr.write(row.index, fmt.Sprintf(`{"format":1,"groups":[{"id":"entry","event":%q,"members":[%s]}]}`, row.event, strings.Join(checks, ",")))
		tr.pin(row.index, checks)
	}
	if _, err := program(); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	next := make(chan bothRow)
	for range bothWays {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for row := range next {
				tr.compare(row)
			}
		}()
	}
	for _, row := range rows {
		next <- row
	}
	close(next)
	wg.Wait()
}

func (tr *trial) today(row bothRow, seen string) (answer, error) {
	runner, err := filepath.Abs(filepath.Join("..", "..", "..", "scripts", "hooks", "run-hook-with-bash.js"))
	if err != nil {
		return answer{}, err
	}
	args := []string{runner, "--chain"}
	if row.alone {
		args = args[:1]
	}
	for _, name := range row.names {
		args = append(args, tr.script(name))
	}
	cmd := exec.Command("node", args...)
	cmd.Dir = cmp.Or(row.dir, tr.dir)
	cmd.Env = append([]string{"PATH=" + os.Getenv("PATH"), "HOME=" + tr.home, "TMPDIR=" + tr.t.TempDir(), "CLAUDE_PROJECT_DIR=" + tr.dir, "SEEN=" + seen}, row.env...)
	cmd.Stdin = strings.NewReader(row.input)
	var out, errOut bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errOut
	err = cmd.Run()
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		err = nil
	}
	return answer{rc: cmd.ProcessState.ExitCode(), out: out.String(), err: errOut.String()}, err
}

func (tr *trial) compare(row bothRow) {
	t, dir := tr.t, tr.t.TempDir()
	then, now := filepath.Join(dir, "today"), filepath.Join(dir, "program")
	want, err := tr.today(row, then)
	if err != nil {
		t.Errorf("%s: %v", row.label, err)
		return
	}
	report := filepath.Join(dir, "report")
	cmd := tr.command(row.event, row.index, report, append([]string{"SEEN=" + now}, row.env...)...)
	cmd.Stdin = strings.NewReader(row.input)
	got := tr.finish(cmd, report)

	ran := lines(then)
	if !slices.Equal(ran, lines(now)) {
		t.Errorf("%s: %q ran, today %q", row.label, lines(now), ran)
	}
	rc, last := 0, "allow"
	if row.denies {
		rc, last = 2, "deny "+ran[max(len(ran)-1, 0)]
	}
	if want.rc != rc || got.rc != map[int]int{0: 0, 2: ExitDeny}[rc] {
		t.Errorf("%s: exit %d, today %d (stderr %q, today %q)", row.label, got.rc, want.rc, got.err, want.err)
		return
	}
	lined := make([]string, 0, len(ran)+1)
	for _, name := range ran {
		lined = append(lined, "ran "+name)
	}
	if !slices.Equal(got.report, append(lined, last)) {
		t.Errorf("%s: report %q", row.label, got.report)
	}
	if got.err != want.err {
		t.Errorf("%s: stderr %q\n today %q", row.label, got.err, want.err)
	}
	if got.out != want.out {
		t.Errorf("%s: stdout %q\n today %q", row.label, got.out, want.out)
	}
}

func says(json, more string) string {
	return "cat <<'END'\n" + json + "\nEND\n" + more
}

func TestBothRunnersRefuse(t *testing.T) {
	const deny = `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"use a && b, not <c>"}}`
	refusals := map[string]string{
		"json":           says(deny, "exit 0\n"),
		"json-stderr":    says(deny, "printf 'said here'>&2\nexit 0\n"),
		"json-blank":     says(deny, "echo ' ' >&2\nexit 0\n"),
		"json-block":     says(`{"reason":" because \u003c ","decision":"block"}`, ""),
		"json-silent":    says(`{"hookSpecificOutput":{"permissionDecision":"deny"}}`, ""),
		"json-spelling":  says("{ \"z\": 1e999,\n  \"hookSpecificOutput\": {\"permissionDecision\": \"deny\", \"permissionDecisionReason\": \"no\"},\n  \"a\": 1.0 }", ""),
		"json-no-end":    "printf '%s' '" + deny + "'\n",
		"two-json":       says(deny, "exit 2\n"),
		"two-json-allow": says(`{"hookSpecificOutput":{"permissionDecision":"allow","permissionDecisionReason":"fine"}}`, "echo no >&2\nexit 2\n"),
		"two-text":       "echo text\nprintf 'no,\\nbecause '>&2\nexit 2\n",
		"two-silent":     "exit 2\n",
		"two-stderr":     "echo '  no  ' >&2\necho >&2\nexit 2\n",
	}
	scripts := map[string]string{
		"heard":  "printf 'heard'>&2\n",
		"allows": says(`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"yes"}}`, ""),
	}
	var rows []bothRow
	for name, body := range refusals {
		scripts[name] = body
		rows = append(rows, atEachPlace(name, true, "heard", "allows")...)
	}
	bothRunners(t, scripts, rows)
}

func TestBothRunnersRefuseAtEveryEnd(t *testing.T) {
	const deny = `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"no, because"}}`
	const marked = "printf '\\xef\\xbb\\xbf%s\\n' '" + deny + "'\n"
	refusals := map[string]string{
		"one":             says(deny, "exit 1\n"),
		"one-warning":     says(deny, "echo a warning >&2\nexit 1\n"),
		"one-repeated":    says(deny, "echo 'no, because of that' >&2\nexit 1\n"),
		"one-silent":      says(`{"decision":"block"}`, "echo a warning >&2\nexit 1\n"),
		"three":           says(`{"decision":"block","reason":"no"}`, "exit 3\n"),
		"killed":          says(deny, "echo a warning >&2\nkill -9 $$\n"),
		"marked":          marked,
		"marked-warning":  "echo a warning >&2\n" + marked,
		"marked-two":      marked + "echo a warning >&2\nexit 2\n",
		"marked-two-bare": marked + "exit 2\n",
	}
	scripts := map[string]string{"heard": "printf 'heard'>&2\n", "quiet": "exit 0\n"}
	var rows []bothRow
	for name, body := range refusals {
		scripts[name] = body
		rows = append(rows, atEachPlace(name, true, "heard", "quiet")...)
	}
	bothRunners(t, scripts, rows)
}

func allowing() map[string]string {
	specific := func(more string) string {
		return says(`{"hookSpecificOutput":{"hookEventName":"PreToolUse",`+more+`}}`, "")
	}
	return map[string]string{
		"quiet":       "exit 0\n",
		"still":       "exit 0\n",
		"message-too": says(`{"systemMessage":"three","hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"more"}}`, ""),
		"allow":       specific(`"permissionDecision":"allow","permissionDecisionReason":"a && b <c> \u2028 \u007f"`),
		"allow-too":   "echo beside >&2\n" + specific(`"permissionDecisionReason":"granted","permissionDecision":"allow"`),
		"allow-bare":  says(`{"hookSpecificOutput":{"permissionDecision":"allow"}}`, ""),
		"ask":         specific(`"permissionDecision":"ask","permissionDecisionReason":"sure?"`),
		"message":     says("{ \"systemMessage\" : \"one\\ntwo\" }", ""),
		"context":     specific(`"additionalContext":"a note\ttab"`),
		"stops":       says(`{"continue":false,"stopReason":"enough"}`, ""),
		"more-keys":   says(`{"z":1,"suppressOutput":true,"hookSpecificOutput":{"updatedInput":{"command":"x"},"hookEventName":"PreToolUse","a":2},"5":0}`, ""),
		"empty":       says("{}", ""),
		"plain":       "printf 'plain && text'\n",
		"loud":        "echo out\nprintf err>&2\n",
		"blank":       "echo ' '\n",
		"list":        "echo '[{\"decision\":\"block\"}]'\n",
		"broken":      `echo '{"hookSpecificOutput":{"permissionDecision":"allow"}'` + "\n",
		"two":         `echo '{"systemMessage":"one"}{"systemMessage":"two"}'` + "\n",
		"trailing":    says(`{"hookSpecificOutput":{"permissionDecision":"allow"}}`, "echo and more\n"),
		"refuse":      "echo no >&2\nexit 2\n",
		"json":        specific(`"permissionDecision":"deny","permissionDecisionReason":"no"`),
	}
}

func TestBothRunnersAllowAtEachPlace(t *testing.T) {
	scripts := allowing()
	var rows []bothRow
	for name := range scripts {
		if !slices.Contains([]string{"still", "message-too", "refuse", "json"}, name) {
			rows = append(rows, atEachPlace(name, false, "still", "message-too")...)
			rows = append(rows, bothRow{label: name + " before a refusal", names: []string{name, "refuse"}, denies: true})
		}
	}
	bothRunners(t, scripts, rows)
}

func TestBothRunnersAllowTogether(t *testing.T) {
	var rows []bothRow
	for _, names := range [][]string{
		{"allow", "quiet"}, {"quiet", "ask"}, {"allow", "allow-too"}, {"allow-too", "quiet", "allow"}, {"allow", "ask"}, {"ask", "allow"},
		{"allow", "message", "context"}, {"allow", "plain", "loud"}, {"plain", "loud", "blank"}, {"allow", "more-keys"}, {"stops", "allow"},
		{"stops", "message"}, {"empty", "quiet"}, {"allow", "broken"}, {"two", "allow", "trailing"}, {"list", "allow"}, {"more-keys", "quiet"},
	} {
		rows = append(rows, bothRow{label: strings.Join(names, ", "), names: names})
	}
	rows = append(rows,
		bothRow{label: "two grants before a refusal", names: []string{"allow", "allow-too", "refuse"}, denies: true},
		bothRow{label: "two grants before a refusal by an answer", names: []string{"allow", "allow-too", "json"}, denies: true},
		bothRow{label: "after a call", event: "PostToolUse", names: []string{"context", "message"}},
		bothRow{label: "after a call, one answer", event: "PostToolUse", names: []string{"quiet", "context"}},
		bothRow{label: "a prompt with plain text", event: "UserPromptSubmit", names: []string{"plain", "quiet"}},
	)
	bothRunners(t, allowing(), rows)
}

// The readiness check knows two answers, silence at exit 0 and a refusal.
func TestBothRunnersReadiness(t *testing.T) {
	const guard = "guard-readiness-tools"
	body, rows := "case \"$CASE\" in\n", []bothRow(nil)
	for i, c := range []struct {
		label, body string
		denies      bool
	}{
		{"silent", "exit 0\n", false},
		{"silent, with a note", "echo note >&2\nexit 0\n", false},
		{"refuses", "echo no >&2\nexit 2\n", true},
		{"refuses by an answer", says(`{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"no"}}`, "exit 2\n"), true},
		{"an allow", says(`{"hookSpecificOutput":{"permissionDecision":"allow"}}`, ""), true},
		{"a refusal at exit 0", says(`{"decision":"block","reason":"no"}`, "echo beside >&2\n"), true},
		{"a blank at exit 0", "echo\n", true},
		{"exit 1", "exit 1\n", true},
		{"exit 3 with text", "echo out\nprintf ' why \\n\\n' >&2\nexit 3\n", true},
		{"killed", "echo why >&2\nkill -9 $$\n", true},
		{"killed, and a child still writes", "(sleep 0.3; echo why >&2) &\nkill -9 $$\n", true},
		{"ended", "kill -TERM $$\nsleep 5\n", true},
	} {
		body += fmt.Sprintf("%d)\n%s;;\n", i, c.body)
		for _, row := range atEachPlace(guard, c.denies, "heard", "message") {
			row.label, row.env = c.label+": "+row.label, []string{fmt.Sprintf("CASE=%d", i)}
			rows = append(rows, row)
		}
	}
	bothRunners(t, map[string]string{guard: body + "esac\n", "heard": "echo heard >&2\n", "message": says(`{"systemMessage":"one"}`, "")}, rows)
}

func TestReportSignalIsNoRefusalByTheReadinessCheck(t *testing.T) {
	tr := newTrial(t, map[string]string{"guard-readiness-tools": sleeps, "next": "exit 0\n"})
	dir := t.TempDir()
	report, pids := filepath.Join(dir, "report"), filepath.Join(dir, "pids")
	cmd := tr.command("PreToolUse", tr.index("PreToolUse", check("guard-readiness-tools"), check("next")), report, "PIDS="+pids)
	defer endLeft(pids)
	a := signalled(t, cmd, report, syscall.SIGTERM, func() bool { return len(lines(pids)) == 2 })
	tr.want("the program is ended", a, 44)
	gone(t, pids)
}

func TestBothRunnersAloneOnStdout(t *testing.T) {
	scripts := allowing()
	scripts["refuse-spaced"] = "echo '  no  ' >&2\necho >&2\nexit 2\n"
	var rows []bothRow
	for name := range scripts {
		if name != "json" {
			rows = append(rows, bothRow{label: name + " alone", event: "PostToolUse", names: []string{name}, denies: strings.HasPrefix(name, "refuse"), alone: true})
		}
	}
	bothRunners(t, scripts, rows)
}

// The check writes the call it was given to stderr, where it is compared.
func TestBothRunnersGiveTheSameCall(t *testing.T) {
	if _, err := exec.LookPath("shfmt"); err != nil {
		t.Skip("today's runner needs shfmt")
	}
	call := func(more string) string {
		return `{"session_id":"s1", "hook_event_name":"PreToolUse","z":1.0,"a":"\u003cb\u003e \u2028 \ud83d\ude00","10":0,"tool_name":"Bash",` + more + `}`
	}
	unrolled := map[string]string{
		"and, append":  `for f in one two; do cat $f && grep -c x \"$f\" >>out; done`,
		"in and out":   `ls > a; for f in one two; do grep \u0026 $f <$f 2>\u00261; done && echo '<é\u2028>'`,
		"two loops":    `for f in a b; do cat $f; done; for g in c d; do head $g; done\n`,
		"short of one": `for f in a; do echo \"\\\\$f\"; done`,
	}
	rows := []bothRow{
		{label: "no loop", input: call(`"tool_input":{"command":"a && b >> c <d"}`)},
		{label: "a loop that stays", input: call(`"tool_input":{"command":"for f in $(ls); do rm $f && b; done"}`)},
		{label: "a loop and no event", input: `{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"` + unrolled["and, append"] + `"}}`},
		{label: "a tool of another harness", input: `{"tool_input":{"limit":1.50,"target_file":"/x <&> \u003c","offset":1},"b":2,"tool_name":"read_file","session_id":"s1","hook_event_name":"preToolUse","1":0}`},
		{label: "a wrapped server's tool", input: `{"tool_name":"t3-code__task_status","session_id":"s1","tool_input":{"tool_name":"t3-code__task_status","tool_input":{"z":"&","a":1}},"hook_event_name":"PreToolUse"}`},
	}
	for name, command := range unrolled {
		rows = append(rows, bothRow{label: name, input: call(`"tool_input":{"z":"&","command":"` + command + `","description":"a > b"},"last":[{"y":1,"x":2}]`)})
	}
	for i := range rows {
		rows[i].names = []string{"shows", "quiet"}
	}
	bothRunners(t, map[string]string{"shows": "cat >&2\n", "quiet": "exit 0\n"}, rows)
}

func TestUnrolledCallIsWrittenAnew(t *testing.T) {
	tr := newTrial(t, map[string]string{"shows": "cat >&2\n", "quiet": "exit 0\n"})
	report := filepath.Join(t.TempDir(), "report")
	cmd := tr.command("PreToolUse", tr.index("PreToolUse", check("shows"), check("quiet")), report)
	cmd.Stdin = strings.NewReader(`{"session_id":"s1","tool_name":"Bash","hook_event_name":"PreToolUse","tool_input":{"command":"for f in one two; do cat $f && ls >>out; done"},"a":1}`)
	a := tr.finish(cmd, report)
	if want := `{"session_id":"s1","tool_name":"Bash","hook_event_name":"PreToolUse","tool_input":{"command":"cat one && >>out ls\ncat two && >>out ls\n"},"a":1}`; a.err != want {
		t.Errorf("the check was given %s\nwant %s", a.err, want)
	}
}

// alive is false for a child that ends within half a second: one that was killed,
// or has ended and is not collected yet, is still listed for a moment.
func alive(pid string) bool {
	for until := time.Now().Add(500 * time.Millisecond); ; time.Sleep(10 * time.Millisecond) {
		state, err := exec.Command("ps", "-o", "stat=", "-p", pid).Output()
		if err != nil || bytes.HasPrefix(bytes.TrimSpace(state), []byte("Z")) {
			return false
		}
		if time.Now().After(until) {
			return true
		}
	}
}

func TestBothRunnersLeaveAChild(t *testing.T) {
	const mustRun = "guard-outside-issue-create"
	leaves := func(call string) string { return call + " &\necho $! >\"$SEEN.pid\"\n" }
	tr := newTrial(t, map[string]string{
		"apart":   leaves("sleep 300 >/dev/null 2>&1 </dev/null"),
		"holds":   leaves("sleep 2"),
		"hangs":   leaves("sleep 60"),
		"refuses": leaves("sleep 60") + "echo no >&2\nexit 2\n",
		mustRun:   leaves("sleep 60") + "exit \"$END\"\n",
		"looks": `p=$(cat "$SEEN.pid")
for _ in 1 2 3 4 5 6; do
	case $(ps -o stat= -p "$p") in '' | Z*) exit 0 ;; esac
	sleep 0.1
done
echo alive >&2
exit 0
`,
		"quiet": "exit 0\n",
		// kill -0 finds an ended check until the program has collected it.
		"watches": leaves("(while kill -0 $$ 2>/dev/null; do sleep 0.01; done)") + "exit 0\n",
	})
	dir := t.TempDir()
	child := func(seen string) string {
		if pid := lines(seen + ".pid"); len(pid) == 1 {
			return pid[0]
		}
		t.Errorf("%s: no child", seen)
		return ""
	}
	ended := func(label, seen string) {
		t.Helper()
		if pid := child(seen); pid != "" && alive(pid) {
			t.Errorf("%s: the child is left", label)
			_ = exec.Command("kill", "-9", pid).Run()
		}
	}
	for _, c := range []struct {
		name string
		left bool
	}{{"apart", true}, {"holds", false}} {
		then, now := filepath.Join(dir, c.name+"-today"), filepath.Join(dir, c.name+"-program")
		index := tr.index("PreToolUse", check(c.name), check("looks"))
		want, err := tr.today(bothRow{names: []string{c.name, "looks"}, input: payload("PreToolUse")}, then)
		if err != nil {
			t.Fatal(err)
		}
		got := tr.run("PreToolUse", index, "SEEN="+now)
		tr.want(c.name, got, 0, "ran "+c.name+".sh", "ran looks.sh", "allow")
		if want.rc != 0 || got.err != want.err || (got.err == "alive\n") != c.left {
			t.Errorf("%s: the next check sees %q, today %q", c.name, got.err, want.err)
		}
		for _, seen := range []string{then, now} {
			pid := child(seen)
			if alive(pid) != c.left {
				t.Errorf("%s: the child is alive: %v", seen, !c.left)
			}
			_ = exec.Command("kill", "-9", pid).Run()
		}
	}
	// A check whose output is still held at its limit has not answered in time.
	for _, c := range []struct {
		label string
		names []string
		end   string
	}{
		{"held in the middle", []string{"hangs", "quiet"}, ""},
		{"held by a refusal", []string{"refuses", "quiet"}, ""},
		{"held by a child that waits for the check's end", []string{"quiet", "watches"}, ""},
		{"held by the last must-run check, 0", []string{"quiet", mustRun}, "0"},
		{"held by the last must-run check, 2", []string{"quiet", mustRun}, "2"},
		{"held by the only check, 0", []string{mustRun}, "0"},
		{"held by the only check, 2", []string{mustRun}, "2"},
	} {
		seen := filepath.Join(dir, strings.ReplaceAll(c.label, " ", "-"))
		checks := make([]string, len(c.names))
		for i, name := range c.names {
			checks[i] = check(name, `,"timeout_ms":2000`)
		}
		got := tr.run("PreToolUse", tr.index("PreToolUse", checks...), "SEEN="+seen, "END="+c.end)
		tr.want(c.label, got, 44)
		if got.took < 2*time.Second {
			t.Errorf("%s: answered after %v, before the limit", c.label, got.took)
		}
		if !strings.Contains(got.err, "still held its output") {
			t.Errorf("%s: %q does not name the held output", c.label, got.err)
		}
		ended(c.label, seen)
	}
}
