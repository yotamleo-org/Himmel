package destructive

import (
	"encoding/json"
	"errors"
	"flag"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

var (
	record = flag.Bool("record", false, "write the script's answers into testdata")
	random = flag.Int("random", 0, "how many random commands to compare as well")
	seed   = flag.Uint64("seed", 1, "the choice of random commands")
)

func suite(tb testing.TB) scripttest.Suite {
	tb.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-destructive-commands.sh")
	if err != nil {
		tb.Fatal(err)
	}
	return scripttest.Suite{Script: script, Data: "testdata", Check: Check}
}

func TestSameAnswerAsScript(t *testing.T) {
	scripttest.Compare(t, suite(t), *record)
}

func TestSameAnswerWithoutALibrary(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	files := []string{
		"scripts/hooks/lib/hook-jq.sh", "scripts/hooks/lib/guard-unwrap.sh",
		"scripts/hooks/lib/shell-tokenize.sh", "scripts/guardrails/lib.sh",
	}
	calls := map[string]scripttest.Case{
		"allowed":      {Tool: "Bash", Command: text("ls")},
		"refused":      {Tool: "Bash", Command: text("git tag -d v1")},
		"nested":       {Tool: "Bash", Command: text("bash -c 'git tag -d v1'")},
		"nested twice": {Tool: "Bash", Command: text(`bash -c "bash -c 'git tag -d v1'"`)},
		"test port":    {Tool: "Bash", Command: text("ssh -p 2235 a@b true"), Env: map[string]string{"HIMMEL_CONSOLE_LEG": "1"}},
		"guest":        {Tool: "Bash", Command: text("bash scripts/vm/guest-exec.sh box -- 'ls'")},
		"PowerShell":   {Tool: "PowerShell", Command: text("Get-Date")},
		"other tool":   {Tool: "Read", Command: text("ls")},
		"no command":   {Tool: "Bash", Command: text("")},
		"empty":        {Input: ""},
		"broken":       {Input: "{"},
		"passed":       {Tool: "Bash", Command: text("git tag -d v1"), Env: map[string]string{"DESTRUCTIVE_OK": "1"}},
	}
	whole := suite(t)
	from := filepath.Dir(filepath.Dir(filepath.Dir(whole.Script)))
	for _, gap := range append([]string{"nothing", "scripts/hooks/lib/", "scripts/"}, files...) {
		to := t.TempDir()
		for _, f := range append([]string{"scripts/hooks/block-destructive-commands.sh"}, files...) {
			if f == gap || (strings.HasSuffix(gap, "/") && f != "scripts/hooks/block-destructive-commands.sh" && strings.HasPrefix(f, gap)) {
				continue
			}
			raw, err := os.ReadFile(filepath.Join(from, f))
			if err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(filepath.Dir(filepath.Join(to, f)), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(to, f), raw, 0o600); err != nil {
				t.Fatal(err)
			}
		}
		s := whole
		s.Script = filepath.Join(to, "scripts/hooks/block-destructive-commands.sh")
		w := scripttest.NewWorld(t, s)
		for name, c := range calls {
			script, got := w.Shell(t, c, time.Minute), w.Go(c)
			if !script.Refuse {
				script.Message = ""
			}
			if script != got {
				t.Errorf("without %s, %s: answers differ\n script %+v\n go     %+v", gap, name, script, got)
			}
		}
	}
}

func text(s string) *string { return &s }

func TestSameAnswerOnRandomCommands(t *testing.T) {
	if *random == 0 {
		t.Skip("asked for with -random")
	}
	scripttest.Random(t, suite(t), *random, *seed, "Bash", "Bash", "PowerShell")
}

func FuzzSameAnswerAsScript(f *testing.F) {
	if testing.Short() {
		f.Skip("runs the script")
	}
	scripttest.Fuzz(f, suite(f), "Bash", "Bash", "PowerShell")
}

func BenchmarkAnswer(b *testing.B) {
	plain := []string{
		"ls -la", "git status --short", "cat README.md", "grep -rn needle src", "go test ./...",
		"git commit -m 'add a file'", "cd core && make", "echo done", "gh pr view 12 --json title", "find . -name '*.go'",
	}
	var long []string
	for _, p := range plain {
		long = append(long, "cat > notes.txt <<'EOF'\n"+strings.Repeat("a line of text, neither short nor long\n", 40)+"EOF\n"+p+" && "+strings.Repeat("echo step; ", 40)+p)
	}
	scripttest.Speed(b, suite(b), map[string][]string{"plain": plain, "long": long})
}

// glibc counts some combining marks as letters; the script answers such a call.
func TestNoAnswerWhereClassesDiffer(t *testing.T) {
	_, err := Check(guards.Input{
		Payload: []byte(`{"tool_name":"Bash","tool_input":{"command":"ls a\u0903"}}`),
		Env:     []string{"LANG=C.UTF-8", "PATH=" + os.Getenv("PATH")},
	})
	if runtime.GOOS == "linux" && !errors.Is(err, guards.ErrNoAnswer) {
		t.Errorf("err = %v, want no answer", err)
	}
}

func TestNoAnswerWithoutTheSwitchNames(t *testing.T) {
	_, err := Check(guards.Input{
		Payload: []byte(`{"tool_name":"Bash","tool_input":{"command":"ls"}}`),
		Env:     []string{"PATH=" + os.Getenv("PATH")},
		Script:  filepath.Join(t.TempDir(), "block-destructive-commands.sh"),
	})
	if !errors.Is(err, guards.ErrNoAnswer) {
		t.Errorf("err = %v, want no answer", err)
	}
}

func TestNoAnswerForOtherWhiteSpace(t *testing.T) {
	spaces := []rune{0x85, 0xa0, 0x1680, 0x2000, 0x2006, 0x2007, 0x2008, 0x200a, 0x2028, 0x202f, 0x205f, 0x3000}
	for _, r := range spaces {
		for _, locale := range []string{"LANG=C", "LANG=en_US.UTF-8"} {
			payload, err := json.Marshal(map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": "ls a" + string(r) + "b"}})
			if err != nil {
				t.Fatal(err)
			}
			if _, err = Check(guards.Input{Payload: payload, Env: []string{locale, "PATH=" + os.Getenv("PATH")}}); !errors.Is(err, guards.ErrNoAnswer) {
				t.Errorf("U+%04X %s: err = %v, want no answer", r, locale, err)
			}
		}
	}
}
