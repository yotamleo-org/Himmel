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
	home := map[string]string{"HOME": "/srv/u"}
	calls := map[string]scripttest.Case{
		"allowed":      {Tool: "Bash", Command: text("ls")},
		"refused":      {Tool: "Bash", Command: text("git tag -d v1")},
		"nested":       {Tool: "Bash", Command: text("bash -c 'git tag -d v1'")},
		"nested twice": {Tool: "Bash", Command: text(`bash -c "bash -c 'git tag -d v1'"`)},
		"scratch":      {Tool: "Bash", Command: text("rm -rf ~/himmel_tmp/a"), Env: home},
		"in a shell":   {Tool: "Bash", Command: text("bash -c 'rm -rf ~/himmel_tmp/a'"), Env: home},
		"behind one":   {Tool: "Bash", Command: text("echo ok && bash -c 'rm -rf ~/himmel_tmp/a'"), Env: home},
		"test port":    {Tool: "Bash", Command: text("ssh -p 2235 a@b true"), Env: map[string]string{"HIMMEL_CONSOLE_LEG": "1"}},
		"guest":        {Tool: "Bash", Command: text("bash scripts/vm/guest-exec.sh box -- 'ls'")},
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
	scripttest.Random(t, suite(t), *random, *seed, "Bash")
}

func FuzzSameAnswerAsScript(f *testing.F) {
	if testing.Short() {
		f.Skip("runs the script")
	}
	scripttest.Fuzz(f, suite(f), "Bash")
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

func TestNoAnswerForBuildFolders(t *testing.T) {
	for cmd, handed := range map[string]bool{
		"rm -rf node_modules":                                true,
		"rm -rf ./dist/* && npm run build":                   true,
		"rm -rf /p/target/debug":                             true,
		"rm -rf notes node_modules":                          true,
		"rm -rf .venv":                                       true,
		"rm -rf package-lock.json":                           true,
		"find . -name '*.pyc' -delete":                       true,
		"find . -name __pycache__ -type d -exec rm -rf {} +": true,
		"find . -name '*.log' -delete":                       false,
		"find notes -name '*.pyc' -delete":                   false,
		"rm -rf notes":                                       false,
		"rm -rf notes && rm -rf dist":                        false,
		"cd notes && rm -rf dist":                            false,
		"rm -rf distant":                                     false,
		"echo ok && rm -rf notes && ls dist":                 false,
	} {
		for _, cwd := range []string{"", "/p"} {
			call := map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": cmd}}
			if cwd != "" {
				call["cwd"] = cwd
			}
			payload, err := json.Marshal(call)
			if err != nil {
				t.Fatal(err)
			}
			d, err := Check(guards.Input{Payload: payload, Env: []string{"PATH=" + os.Getenv("PATH")}, Script: suite(t).Script})
			if want := handed && cwd != ""; errors.Is(err, guards.ErrNoAnswer) != want || d.Refuse == want {
				t.Errorf("%q with cwd %q: %+v, %v; handed to the script = %v wanted", cmd, cwd, d, err, want)
			}
		}
	}
}

func TestNoAnswerForTextBlocks(t *testing.T) {
	for cmd, handed := range map[string]bool{
		"cat > a/n.md <<'E'\ngit tag -d v1\nE":             true,
		"cd a && cat >> n.md <<-'E'\n\tgit tag -d v1\n\tE": true,
		"python3 - <<'E'\ngit tag -d v1\nE":                true,
		"cat > ./n.md <<'E'\ngit tag -d v1\nE":             true,
		"cat > ../n.md <<'E'\ngit tag -d v1\nE":            true,
		"cat > r.sh <<'E'\ngit tag -d v1\nE\nbash r.sh":    true,
		"cat <<'E'\ngit tag -d v1\nE":                      false,
		"bash <<'E'\ngit tag -d v1\nE":                     false,
		"cat <<'E' | sh\ngit tag -d v1\nE":                 false,
		"cat > n.md <<E\n$(git tag -d v1)\nE":              false,
		"cat > .git/config <<'E'\nx\nE\ngit tag -d v1":     false,
		"cat > n.md <<'E'\ngit tag -d v1":                  false,
	} {
		payload, err := json.Marshal(map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": cmd}})
		if err != nil {
			t.Fatal(err)
		}
		d, err := Check(guards.Input{Payload: payload, Env: []string{"PATH=" + os.Getenv("PATH")}, Script: suite(t).Script})
		if errors.Is(err, guards.ErrNoAnswer) != handed || d.Refuse == handed {
			t.Errorf("%q: %+v, %v; handed to the script = %v wanted", cmd, d, err, handed)
		}
	}
}

func TestNoAnswerForOtherWhiteSpace(t *testing.T) {
	spaces := []rune{'\v', '\f', 0x85, 0xa0, 0x1680, 0x2000, 0x2006, 0x2007, 0x2008, 0x200a, 0x2028, 0x202f, 0x205f, 0x3000}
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
