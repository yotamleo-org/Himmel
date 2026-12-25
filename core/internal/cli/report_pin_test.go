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
	return fmt.Sprintf("PHASE_PIN_PROGRAM=%064d\nPHASE_PIN_INDEX=%s\nPHASE_PIN_CHECKS=%s\nPHASE_PIN_WRAPPER=%s\n", 0,
		digest(p.t, p.index), digest(p.t, p.list), digest(p.t, p.wrapper))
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

	for label, body := range map[string]string{
		"empty":                "",
		"a missing line":       whole[:strings.Index(whole, "PHASE_PIN_WRAPPER")],
		"a comment":            "# pin\n" + whole,
		"a quoted digest":      strings.Replace(whole, "INDEX="+digest(t, p.index), `INDEX="`+digest(t, p.index)+`"`, 1),
		"an export":            strings.Replace(whole, "PHASE_PIN_INDEX", "export PHASE_PIN_INDEX", 1),
		"another order":        strings.SplitAfter(whole, "\n")[1] + strings.SplitAfter(whole, "\n")[0] + strings.Join(strings.SplitAfter(whole, "\n")[2:], ""),
		"capitals":             strings.Replace(whole, digest(t, p.index), strings.ToUpper(digest(t, p.index)), 1),
		"a short digest":       strings.Replace(whole, "PROGRAM=0", "PROGRAM=", 1),
		"one line too many":    whole + "PHASE_PIN_MORE=1\n",
		"no newline at end":    strings.TrimSuffix(whole, "\n"),
		"carriage returns":     strings.ReplaceAll(whole, "\n", "\r\n"),
		"a line written twice": strings.SplitAfter(whole, "\n")[0] + whole,
	} {
		p.write(p.pin, body)
		p.record()
		p.undecided("a recorded pin file with "+label, "another form")
	}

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
