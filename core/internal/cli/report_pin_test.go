package cli

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type pinnedTrial struct {
	*trial
	index, list, wrapper, pin string
}

func digest(t *testing.T, path string) string {
	t.Helper()
	body, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return fmt.Sprintf("%x", sha256.Sum256(body))
}

func (p *pinnedTrial) pinBody() string {
	p.t.Helper()
	return pinHead(p.t, p.wrapper) + pinLine(p.t, p.index)
}

func pinnedIndex(names []string, more ...string) string {
	checks := make([]string, len(names))
	for i, name := range names {
		checks[i] = check(name, more...)
	}
	return fmt.Sprintf(`{"format":1,"groups":[{"id":"entry","event":"PreToolUse","members":[%s]}]}`, strings.Join(checks, ","))
}

// newPinned makes a chain with its index, list, wrapper and pin file, all of
// them committed and in today's session record.
func newPinned(t *testing.T, scripts map[string]string, names []string, more ...string) *pinnedTrial {
	t.Helper()
	p := &pinnedTrial{trial: newTrial(t, scripts, func(r map[string]map[string]any) { delete(r, "lib/part") })}
	phase := filepath.Join(p.dir, "scripts", "himmel", "phase")
	p.index, p.list = filepath.Join(phase, "chain.json"), filepath.Join(phase, "chain.checks")
	p.wrapper = filepath.Join(p.dir, "scripts", "himmel", "phase-entry.sh")
	p.pin = filepath.Join(p.dir, "scripts", "hooks", "lib", "phase-pin.sh")
	p.write(p.index, pinnedIndex(names, more...))
	p.write(p.list, strings.Join(names, ".sh\n")+".sh\n")
	p.write(p.wrapper, "exit 0\n")
	p.write(p.pin, p.pinBody())
	p.record()
	return p
}

func (p *pinnedTrial) record() {
	p.t.Helper()
	p.git("add", ".")
	p.git("commit", "-qm", "pinned", "--allow-empty")
	p.git("update-ref", "refs/remotes/origin/main", "HEAD")
	if err := os.RemoveAll(filepath.Join(p.home, ".claude")); err != nil {
		p.t.Fatal(err)
	}
	recorded(p.trial)
}

func (p *pinnedTrial) undecided(label, cause string) {
	p.t.Helper()
	a := p.run("PreToolUse", p.index)
	p.want(label, a, 44)
	if !strings.Contains(a.err, cause) {
		p.t.Errorf("%s: %q does not name %q", label, a.err, cause)
	}
}

func TestReportPinFile(t *testing.T) {
	p := newPinned(t, map[string]string{"one": "exit 0\n", "two": "exit 0\n", "refuse": "echo no >&2\nexit 2\n"}, []string{"one", "two"})
	allowed := func(label string) {
		t.Helper()
		p.want(label, p.run("PreToolUse", p.index), 0, "ran one.sh", "ran two.sh", "allow")
	}
	allowed("a pinned chain")
	whole := p.pinBody()

	for _, c := range []struct{ label, path, cause string }{
		{"the index changed", p.index, "the index differs"},
		{"the list changed", p.list, "the list of checks differs"},
		{"the wrapper changed", p.wrapper, "the wrapper differs"},
		{"the pin file changed", p.pin, "phase-pin.sh differs from the session record"},
	} {
		body, err := os.ReadFile(c.path)
		if err != nil {
			t.Fatal(err)
		}
		p.write(c.path, string(body)+"\n")
		p.undecided(c.label, c.cause)
		if err := os.Remove(c.path); err != nil {
			t.Fatal(err)
		}
		p.undecided(c.label+": gone", filepath.Base(c.path))
		p.write(c.path, string(body))
	}
	allowed("unchanged again")

	if err := os.Remove(p.pin); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(p.list); err != nil {
		t.Fatal(err)
	}
	p.undecided("no pin file and no list, but the record holds one", "phase-pin.sh")
	p.write(p.list, "one.sh\ntwo.sh\n")
	p.write(p.pin, whole)
	p.want("an entry after the call has no pin", p.run("PostToolUse", p.trial.index("PostToolUse", check("one"))), 0, "ran one.sh", "allow")

	row := strings.SplitAfter(whole, "\n")
	system := func(name string) string { return fmt.Sprintf("export PHASE_PIN_PROGRAM_%s=%064d\n", name, 0) }
	p.write(p.pin, row[0]+row[1]+system("darwin_arm64")+system("linux_amd64")+row[2]+row[3])
	p.record()
	allowed("a pin file with a digest per system")
	for label, body := range map[string]string{
		"empty":               "",
		"a comment":           "# pin\n" + whole,
		"no shell line":       strings.Join(row[1:], ""),
		"no program line":     row[0] + strings.Join(row[2:], ""),
		"no wrapper line":     row[0] + row[1] + row[3],
		"a blank line":        strings.Replace(whole, "export PHASE_PIN_ENTRY", "\nexport PHASE_PIN_ENTRY", 1),
		"a blank line at end": whole + "\n",
		"two spaces":          strings.Replace(whole, "'chain ", "'chain  ", 1),
		"double quotes":       strings.ReplaceAll(whole, "'", `"`),
		"a quoted digest":     strings.Replace(whole, "WRAPPER="+digest(t, p.wrapper), `WRAPPER="`+digest(t, p.wrapper)+`"`, 1),
		"a value unexported":  strings.Replace(whole, "export PHASE_PIN_ENTRY", "PHASE_PIN_ENTRY", 1),
		"63 digits":           strings.Replace(whole, digest(t, p.index), digest(t, p.index)[1:], 1),
		"two dots in a name":  strings.Replace(whole, "'chain ", "'a.b.chain ", 1),
		"a dot first":         strings.Replace(whole, "'chain ", "'.chain ", 1),
		"a dot last":          strings.Replace(whole, "'chain ", "'chain. ", 1),
		"the old form": fmt.Sprintf("# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%064d\nexport PHASE_PIN_INDEX=%s\nexport PHASE_PIN_CHECKS=%s\nexport PHASE_PIN_WRAPPER=%s\n", 0,
			digest(t, p.index), digest(t, p.list), digest(t, p.wrapper)),
		"another order":        row[0] + row[2] + row[1] + row[3],
		"capitals":             strings.Replace(whole, digest(t, p.index), strings.ToUpper(digest(t, p.index)), 1),
		"a short digest":       strings.Replace(whole, "PROGRAM=0", "PROGRAM=", 1),
		"one line too many":    whole + "PHASE_PIN_MORE=1\n",
		"no newline at end":    strings.TrimSuffix(whole, "\n"),
		"carriage returns":     strings.ReplaceAll(whole, "\n", "\r\n"),
		"a system twice":       row[0] + row[1] + system("linux_amd64") + system("linux_amd64") + row[2] + row[3],
		"systems out of order": row[0] + row[1] + system("linux_amd64") + system("darwin_arm64") + row[2] + row[3],
		"an unknown system":    row[0] + row[1] + system("solaris_sparc") + row[2] + row[3],
		"a late system":        row[0] + row[1] + row[2] + system("linux_amd64") + row[3],
		"systems and no more":  row[0] + row[1] + system("linux_amd64"),
		"a line written twice": row[0] + row[1] + strings.Join(row[1:], ""),
	} {
		p.write(p.pin, body)
		p.record()
		p.undecided("a recorded pin file with "+label, "another form")
	}

	p.write(p.pin, strings.Replace(whole, "'chain ", "'Chain ", 1))
	p.record()
	p.undecided("a name in capitals", "no line for the index chain.json")

	p.write(p.pin, whole)
	p.record()
	allowed("the whole pin file, recorded")
	if err := os.RemoveAll(filepath.Join(p.home, ".claude")); err != nil {
		t.Fatal(err)
	}
	p.undecided("a session without a record", "no record")
	if err := os.Remove(p.pin); err != nil {
		t.Fatal(err)
	}
	p.record()
	p.undecided("a list and no pin file", "phase-pin.sh")
	p.write(p.pin, whole)
	p.undecided("a pin file with no entry in the record", "not in the session record")
}

// Two entries before a call and one after it, each with its own line.
func TestReportPinFileWithMoreEntries(t *testing.T) {
	names := []string{"one", "two"}
	p := newPinned(t, map[string]string{"one": "exit 0\n", "two": "exit 0\n"}, names)
	second := filepath.Join(filepath.Dir(p.index), "alone.json")
	p.write(second, pinnedIndex(names[1:]))
	p.write(strings.TrimSuffix(second, ".json")+".checks", "two.sh\n")
	after := filepath.Join(filepath.Dir(p.index), "after-2.json")
	p.write(after, strings.Replace(pinnedIndex(names[:1]), "PreToolUse", "PostToolUse", 1))
	p.write(strings.TrimSuffix(after, ".json")+".checks", "one.sh\n")
	p.record()
	head, a, b, c := pinHead(t, p.wrapper), pinLine(t, second), pinLine(t, p.index), pinLine(t, after)
	both := func(label string) {
		t.Helper()
		p.want(label+": the first", p.run("PreToolUse", second), 0, "ran two.sh", "allow")
		p.want(label+": the second", p.run("PreToolUse", p.index), 0, "ran one.sh", "ran two.sh", "allow")
	}
	neither := func(label, cause string) {
		t.Helper()
		for _, index := range []string{second, p.index} {
			got := p.run("PreToolUse", index)
			p.want(label, got, 44)
			if !strings.Contains(got.err, cause) {
				t.Errorf("%s: %q does not name %q", label, got.err, cause)
			}
		}
	}
	pin := func(body string) {
		t.Helper()
		p.write(p.pin, body)
		p.vouch(pinPath)
	}
	pin(head + a + b)
	both("two entries")
	p.want("an entry after a call with no line", p.run("PostToolUse", after), 0, "ran one.sh", "allow")
	pin(head + c + a + b)
	both("three entries")
	p.want("an entry after a call with its line", p.run("PostToolUse", after), 0, "ran one.sh", "allow")
	pin(head + strings.Replace(c, digest(t, after), digest(t, second), 1) + a + b)
	both("a wrong line of another entry")
	p.want("an entry after a call with a wrong line", p.run("PostToolUse", after), 44)
	pin(head)
	neither("no entry", "no line for the index")
	for label, lines := range map[string]string{"a name twice": a + b + b, "names not sorted": b + a} {
		pin(head + lines)
		neither(label, "another form")
	}
	sums := func(line string) string {
		value := line[strings.Index(line, "'"):]
		return value[strings.Index(value, " "):]
	}
	pin(head + strings.Replace(a, sums(a), sums(b), 1) + strings.Replace(b, sums(b), sums(a), 1))
	neither("two entries with their sums swapped", "differs from the pin file")
	pin(head + a)
	p.want("an entry with its line", p.run("PreToolUse", second), 0, "ran two.sh", "allow")
	p.undecided("another entry without a line", "no line for the index")
}

// The names of the chain and the single entries, in the order in which the pin
// file's writer puts them.
var pinnedNames = strings.Fields(`
	PermissionRequest.afk-prompt-to-request PermissionRequest.permission-allow-gate-shapes
	PreToolUse.auto-arm-on-cap PreToolUse.block-backend-tier PreToolUse.block-subagent-park
	PreToolUse.block-t3code-unwatch-open-pr PreToolUse.block-worker-askuserquestion PreToolUse.guard-agent-model
	PreToolUse.guard-t3-route PreToolUse.guard-t3-thread-tools PreToolUse.guard-worker-context-handoff
	PreToolUse.guard-worker-milestone-message PreToolUse.guard-worker-wakeup PreToolUse.mcp-policy
	PreToolUse.orchestrator-inline-guard PreToolUse.record-subagent-state PreToolUse.redirect-webfetch-walled-hosts
	shell-chain`)

func TestReportPinFileNamesEventAndCheck(t *testing.T) {
	p := newPinned(t, map[string]string{"one": "exit 0\n", "two": "exit 0\n"}, []string{"one", "two"})
	path := func(name string) string { return filepath.Join(filepath.Dir(p.index), name+".json") }
	entry := func(name string) string {
		t.Helper()
		body, list := pinnedIndex([]string{"one"}), "one.sh\n"
		if name == "shell-chain" {
			body, list = pinnedIndex([]string{"one", "two"}), "one.sh\ntwo.sh\n"
		}
		if strings.HasPrefix(name, "PermissionRequest.") {
			body = strings.Replace(body, "PreToolUse", "PermissionRequest", 1)
		}
		p.write(path(name), body)
		p.write(strings.TrimSuffix(path(name), ".json")+".checks", list)
		return pinLine(t, path(name))
	}
	pin := func(names ...string) {
		t.Helper()
		body := pinHead(t, p.wrapper)
		for _, name := range names {
			body += entry(name)
		}
		p.write(p.pin, body)
		p.vouch(pinPath)
	}
	runs := func(label, event, name string, ran ...string) {
		t.Helper()
		p.want(label+": "+name, p.run(event, path(name)), 0, append(ran, "allow")...)
	}
	fails := func(label, event, name, cause string) {
		t.Helper()
		a := p.run(event, path(name))
		p.want(label+": "+name, a, 44)
		if !strings.Contains(a.err, cause) {
			t.Errorf("%s: %q does not name %q", label, a.err, cause)
		}
	}
	pin(pinnedNames...)
	runs("all", "PreToolUse", "shell-chain", "ran one.sh", "ran two.sh")
	runs("all", "PreToolUse", "PreToolUse.block-subagent-park", "ran one.sh")
	runs("all", "PermissionRequest", "PermissionRequest.afk-prompt-to-request", "ran one.sh")
	entry("PreToolUse.nobody")
	fails("all", "PreToolUse", "PreToolUse.nobody", "no line for the index PreToolUse.nobody.json")

	pin("PermissionRequest.same", "PreToolUse.same")
	runs("one name on two events", "PermissionRequest", "PermissionRequest.same", "ran one.sh")
	runs("one name on two events", "PreToolUse", "PreToolUse.same", "ran one.sh")

	// Small letters sort after "shell-chain", event names before it.
	pin("PreToolUse.x", "shell-chain", "shell-chain.x", "stop.x")
	runs("the chain between single lines", "PreToolUse", "shell-chain", "ran one.sh", "ran two.sh")
	for _, name := range []string{"PreToolUse.x", "shell-chain.x", "stop.x"} {
		runs("a single line beside the chain", "PreToolUse", name, "ran one.sh")
	}

	for label, names := range map[string][]string{
		"the chain first":         {"shell-chain", "PreToolUse.x"},
		"a name twice":            {"PreToolUse.x", "PreToolUse.x", "shell-chain"},
		"capitals, folded order":  {"PreToolUse.x", "PreToolUse.X", "shell-chain"},
		"capitals, folded, plain": {"PreToolUse.x", "shell-chain", "Shell-chain"},
	} {
		pin(names...)
		fails(label, "PreToolUse", "shell-chain", "another form")
		fails(label, "PreToolUse", "PreToolUse.x", "another form")
	}
}

func TestReportNoPinIsAFault(t *testing.T) {
	tr := newTrial(t, map[string]string{"quiet": "exit 0\n", "two": "exit 0\n"})
	index := func(event string, checks ...string) string {
		path := filepath.Join(tr.home, "plain.json")
		tr.write(path, fmt.Sprintf(`{"format":1,"groups":[{"id":"entry","event":%q,"members":[%s]}]}`, event, strings.Join(checks, ",")))
		return path
	}
	calls := func(label string) {
		t.Helper()
		for _, event := range []string{"PreToolUse", "PermissionRequest", "UserPromptSubmit", "PreCompact"} {
			for _, checks := range [][]string{{check("quiet")}, {check("quiet"), check("two")}} {
				a := tr.run(event, index(event, checks...))
				tr.want(label+", "+event, a, 44)
				if !strings.Contains(a.err, "the pin file") {
					t.Errorf("%s, %s: %q does not name the pin file", label, event, a.err)
				}
			}
		}
		for _, event := range []string{"PostToolUse", "Stop"} {
			tr.want(label+", "+event, tr.run(event, index(event, check("quiet"))), 0, "ran quiet.sh", "allow")
		}
	}
	calls("no pin and no record")
	recorded(tr)
	calls("no pin and a record without one")
}

func TestReportListOfChecks(t *testing.T) {
	names := []string{"one", "two", "three"}
	p := newPinned(t, map[string]string{"one": "exit 0\n", "two": "exit 0\n", "three": "exit 0\n", "four": "exit 0\n"}, names)
	for label, list := range map[string]string{
		"another name":      "one.sh\ntwo.sh\nfour.sh\n",
		"another order":     "two.sh\none.sh\nthree.sh\n",
		"one too few":       "one.sh\ntwo.sh\n",
		"one too many":      "one.sh\ntwo.sh\nthree.sh\nfour.sh\n",
		"a blank line":      "one.sh\ntwo.sh\n\nthree.sh\n",
		"a comment":         "# checks\none.sh\ntwo.sh\nthree.sh\n",
		"a path":            "scripts/hooks/one.sh\ntwo.sh\nthree.sh\n",
		"no newline at end": "one.sh\ntwo.sh\nthree.sh",
		"nothing":           "",
	} {
		p.write(p.list, list)
		p.write(p.pin, p.pinBody())
		p.record()
		p.undecided("a pinned list with "+label, "the list of checks and the index")
	}
	p.write(p.list, "one.sh\ntwo.sh\nthree.sh\n")
	p.write(p.pin, p.pinBody())
	p.record()
	p.want("the fitting list", p.run("PreToolUse", p.index), 0, "ran one.sh", "ran two.sh", "ran three.sh", "allow")
}
