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
	"syscall"
	"testing"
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
	for _, name := range row.names {
		args = append(args, tr.script(name))
	}
	cmd := exec.Command("node", args...)
	cmd.Dir = tr.dir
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
	whole := func(s string) bool { return json.Valid([]byte(s)) && strings.HasPrefix(s, "{") }
	if row.denies && !whole(want.out) {
		// The answer of a refusal is one whole object, also where today's is none.
		if !whole(got.out) || !strings.Contains(got.out, `"deny"`) {
			t.Errorf("%s: a refusal without one whole object: %q", row.label, got.out)
		}
		return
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
