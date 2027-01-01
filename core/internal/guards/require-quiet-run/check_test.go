package quietrun

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

var (
	record  = flag.Bool("record", false, "write the script's answers into testdata")
	compare = flag.Bool("compare", false, "compare every made-up and collected command with the script")
	shard   = flag.String("shard", "0/1", "which part of the comparison to run, as i/n")
	measure = flag.Bool("measure", false, "processor time of the eight command lines, script and Go")
)

func suite(tb testing.TB) scripttest.Suite {
	tb.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/require-quiet-run.sh")
	if err != nil {
		tb.Fatal(err)
	}
	return scripttest.Suite{Script: script, Data: "testdata", Check: Check}
}

func TestSameAnswerAsScript(t *testing.T) {
	scripttest.Compare(t, suite(t), *record)
}

func FuzzSameAnswerAsScript(f *testing.F) {
	if testing.Short() {
		f.Skip("runs the script")
	}
	scripttest.Fuzz(f, suite(f), "Bash")
}

func TestSameAnswerWithoutALibrary(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	files := []string{"scripts/hooks/require-quiet-run.sh", "scripts/hooks/lib/hook-jq.sh", "scripts/hooks/lib/guard-unwrap.sh", "scripts/hooks/lib/shell-tokenize.sh"}
	whole := suite(t)
	from := filepath.Dir(filepath.Dir(filepath.Dir(whole.Script)))
	for _, gap := range files[1:] {
		to := t.TempDir()
		for _, f := range files {
			if f == gap {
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
		s.Script = filepath.Join(to, files[0])
		w := scripttest.NewWorld(t, s)
		for _, text := range []string{"ls", "bash scripts/test-a.sh", ""} {
			c := scripttest.Case{Tool: "Bash", Command: &text}
			script, got := w.Shell(t, c, time.Minute), w.Go(c)
			if script != got {
				t.Errorf("without %s, %q: answers differ\n script %+v\n go     %+v", gap, text, script, got)
			}
		}
	}
}

func TestCommandStartedByAnotherIsRefused(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := newWorld(t)
	c := call{payload: payloadOf("flock f bash scripts/test-a.sh")}
	script, err := w.shell(c)
	if err != nil || script.code != 2 {
		t.Errorf("the script does not refuse: %+v, %v", script, err)
	}
	if got, err := w.port(c); err != nil || got != script {
		t.Errorf("answers differ\n script %+v\n go     %+v, %v", script, got, err)
	}
}

type call struct {
	group, payload string
	env            []string
	noJQ, jqFile   bool
	noHome         bool
}

func payloadOf(command string) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": command}}); err != nil {
		panic(err)
	}
	return strings.TrimSuffix(b.String(), "\n")
}

var (
	singles = regexp.MustCompile(`'([^']{2,600})'`)
	doubles = regexp.MustCompile(`"((?:\\.|[^"\\]){2,600})"`)
)

// collected holds every command of the ported checks' test data and every quoted
// string of the hook suites.
func collected(t *testing.T) []call {
	t.Helper()
	var out []call
	seen := map[string]bool{}
	add := func(group, command string) {
		if !seen[command] {
			seen[command] = true
			out = append(out, call{group: group, payload: payloadOf(command)})
		}
	}
	data, err := filepath.Glob("../*/testdata/cases.jsonl")
	if err != nil || len(data) == 0 {
		t.Fatal("no test data of other checks", err)
	}
	for _, path := range data {
		for _, c := range scripttest.Load(t, path) {
			if c.Command != nil && len(*c.Command) < 4000 {
				add("other checks' data", *c.Command)
			}
		}
	}
	suites, err := filepath.Glob("../../../../scripts/hooks/test-*.sh")
	if err != nil || len(suites) == 0 {
		t.Fatal("no hook suites", err)
	}
	for _, path := range suites {
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		group := "other suites' strings"
		if strings.HasSuffix(path, "test-require-quiet-run.sh") {
			group = "own suite's strings"
		}
		for _, re := range []*regexp.Regexp{singles, doubles} {
			for _, m := range re.FindAllStringSubmatch(string(raw), -1) {
				text := m[1]
				if re == doubles {
					text = strings.NewReplacer(`\"`, `"`, `\\`, `\`, `\$`, "$", "\\`", "`").Replace(text)
				}
				add(group, text)
			}
		}
	}
	return out
}

func made() []call {
	var out []call
	seen := map[string]bool{}
	add := func(group, command string) {
		if !seen[command] {
			seen[command] = true
			out = append(out, call{group: group, payload: payloadOf(command)})
		}
	}
	suites := []string{
		"scripts/test-check-ci.sh", "scripts/ci/run-shell-tests.sh", "scripts/hooks/test-a.b.sh", "scripts/test-.sh",
		"scripts/ci/test-x_y.sh", "scripts/quiet-run.sh", "scripts/test-a.sh.bak", "Scripts/test-a.sh",
		"scripts//test-a.sh", "scripts/é/test-é.sh", "scripts/a b/test-a.sh", "scripts/ci/run-shell-tests.shx",
	}
	heads := []string{"bash ", "sh ", "./", "", "zsh ", "bash  ", "bash\t", "bash ./", "/bin/bash ", "bash -x ", "source ", ". ", "bash.exe ", "BASH "}
	for _, h := range heads {
		for _, s := range suites {
			add("head and suite", h+s)
		}
	}
	prefixes := []string{
		"", "  ", "if ", "then ", "elif ", "else ", "until ", "! ", "time ", "env ", "A=1 ", "A=1 B='x y' ", "env A=1 ", "env -C /tmp ",
		"nice ", "timeout 5 ", "sudo -u x ", "command ", "command -v ", "exec ", "nohup ", "xargs -n1 ", "do ", "while ", "x; ", "x && ",
		"x || ", "x | ", "x & ", "( ", "{ ", "$( ", "` ", "cd /tmp && ", "echo ", "cat ", "git commit -m ", "\\\n", "> log ", "2>&1 ",
	}
	run := "bash scripts/test-a.sh"
	forms := []func(string) string{
		func(s string) string { return s },
		func(s string) string { return "bash -c '" + s + "'" },
		func(s string) string { return `bash -c "` + s + `"` },
		func(s string) string { return `bash -c "bash -c '` + s + `'"` },
		func(s string) string { return "eval '" + s + "'" },
		func(s string) string { return "echo '" + s + "'" },
		func(s string) string { return `echo "` + s + `"` },
		func(s string) string { return `echo "$(` + s + `)"` },
		func(s string) string { return "echo `" + s + "`" },
		func(s string) string { return "echo '; " + s + "'" },
		func(s string) string { return `echo "; ` + s + `"` },
		func(s string) string { return `echo "x\"; ` + s + `"` },
		func(s string) string { return "echo 'unterminated " + s },
		func(s string) string { return "echo \"unterminated; " + s },
		func(s string) string { return "cat <<EOF\n" + s + "\nEOF" },
		func(s string) string { return "cat <<'EOF'\n" + s + "\nEOF" },
		func(s string) string { return "cat <<\"EOF\"\n$(" + s + ")\nEOF" },
		func(s string) string { return "cat <<-EOF\n\t" + s + "\n\tEOF" },
		func(s string) string { return "bash <<EOF\n" + s + "\nEOF" },
		func(s string) string { return "cat <<\\EOF | bash\n" + s + "\nEOF" },
		func(s string) string { return "cat <<EOF | env sh\n" + s + "\nEOF" },
		func(s string) string { return "x; . <<EOF\n" + s + "\nEOF" },
		func(s string) string { return "cat <<EOF\n$(" + s + ")\nEOF" },
		func(s string) string { return "cat <<EOF\n`x`\n" + s + "\nEOF" },
		func(s string) string { return "cat <<EOF\n" + s },
		func(s string) string { return "cat <<''\n" + s + "\n\n" + s },
		func(s string) string { return "cat <<<EOF\n" + s },
		func(s string) string { return "echo '<<EOF'\n" + s },
		func(s string) string { return "cat << A <<B\n" + s + "\nA\n" + s + "\nB" },
		func(s string) string { return "cat <<EOF\nx\nEOF\n" + s },
		func(s string) string { return s + "\r\n" },
		func(s string) string { return "x\r" + s },
		func(s string) string { return s + " # c" },
		func(s string) string { return s + " > log 2>&1; echo rc=$?" },
		func(s string) string { return "a \\\n&& " + s },
		func(s string) string { return strings.Replace(s, " ", " \\\n", 1) },
		func(s string) string { return strings.Replace(s, "bash", "b\\ash", 1) },
		func(s string) string { return strings.Replace(s, "bash", "ba''sh", 1) },
		func(s string) string { return strings.Replace(s, "scripts/", `"scripts/"`, 1) },
		func(s string) string { return strings.Replace(s, "scripts/", "${D}scripts/", 1) },
		func(s string) string { return "case x in a) " + s + ";; esac" },
		func(s string) string { return "f() { " + s + "; }; f" },
	}
	for _, p := range prefixes {
		for _, f := range forms {
			add("prefix and form", f(p+run))
		}
	}
	for _, f := range forms {
		for _, s := range []string{
			"bash scripts/ci/run-shell-tests.sh", "bash scripts/quiet-run.sh suite -- bash scripts/test-a.sh",
			"./scripts/quiet-run.sh a -- true", "bash 'scripts/test-a.sh'", "ls scripts/test-a.sh",
			"bash scripts/quiet-run.sh a -- true; bash scripts/test-a.sh",
		} {
			add("form and command", f(s))
		}
	}
	loops := []string{"until ! ", "while ", "until ", "while ! ", "while\t", "if ", "x;until  !  ", "_while ", "awhile "}
	flags := []string{"-f ", "-xf ", "-x -f ", "-af ", "-a ", "", "--full ", "-f -a ", "-u 0 -f "}
	patterns := []string{
		"foo", "'foo bar'", "\"foo\"", "[c]lear", "[f]oo", "a.c", "a.*b", "a|b", "(x)", "^x", "x$", "x{2}", `\.sh`, "é", "a+", "*a",
		"[^a]", "[a-z]+", "[z-a]", "[:a]", "[a-]", "'a'b", "\"$P\"", "$P", `foo\`, "a??", "[[:alpha:]]", "check-ci.sh", "''", "-f",
		"'until x'", "a\\|b", "'a b' c", "<x>", "p.sh[", "while", "pgrep", "'[w]hile pgrep'",
	}
	for _, l := range loops {
		for _, f := range flags {
			for _, p := range patterns {
				add("pgrep wait", l+"pgrep "+f+p+" >/dev/null; do sleep 1; done")
			}
		}
	}
	for _, p := range patterns {
		add("pgrep wait", "while pgrep -f "+p)
		add("pgrep wait", "bash -c 'while pgrep -f "+p+"; do :; done'")
		add("pgrep wait", "cat <<EOF\nwhile pgrep -f "+p+"\nEOF")
		add("pgrep wait", "echo 'while pgrep -f "+p+"'")
		add("pgrep wait", "while kill -0 1; do :; done; while pgrep -f [q] ; do :; done; while pgrep -f "+p+"; do :; done")
	}
	for _, c := range []string{
		"", " ", "\n", "\n\n", "\r", ";", "&&", "'", "\"", "`", "$(", "<<", "<<EOF", "\\", "a\u0000b", "bash\u0000 scripts/test-a.sh",
		"bash\u00a0scripts/test-a.sh", "bash\vscripts/test-a.sh", "bash\fscripts/test-a.sh", "bash scripts/test-a.sh\x01\x7f",
		"echo \u0903; bash scripts/test-a.sh", "echo é😀; bash scripts/test-a.sh", "éwhile pgrep -f x", "while pgrep -f a.b # a\u00e9b",
		strings.Repeat("echo a; ", 2000) + run, "echo '" + strings.Repeat("x", 40000) + "'; " + run,
		"echo \"" + strings.Repeat("\\\" ; ", 3000) + "\"; " + run, strings.Repeat("A=1 ", 1500) + run,
		"cat <<EOF\n" + strings.Repeat("line of prose\n", 2000) + "EOF\n" + run,
		"bash -c '" + strings.Repeat("echo a; ", 17000) + run + "'",
		strings.Repeat("bash -c x; ", 40) + run, strings.Repeat("eval ", 12) + run, strings.Repeat("env ", 12) + run,
	} {
		add("odd and long", c)
	}
	for _, p := range []string{
		"", " ", "{", "}", "[]", "null", "true", "7", `"x"`, "{}", `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":null}`,
		`{"tool_name":"Bash","tool_input":"x"}`, `{"tool_name":"Bash","tool_input":[]}`, `{"tool_name":7,"tool_input":{}}`,
		`{"tool_name":false,"tool_input":{"command":"bash scripts/test-a.sh"}}`, `{"tool_name":"Read","tool_input":{"command":"bash scripts/test-a.sh"}}`,
		`{"tool_name":"Bash\r","tool_input":{"command":"bash scripts/test-a.sh"}}`, `{"tool_name":"Bash\n","tool_input":{"command":"bash scripts/test-a.sh"}}`,
		`{"tool_name":"Bash","tool_input":{"cmd":"bash scripts/test-a.sh"}}`, `{"tool_name":"Bash","tool_input":{"command":false,"cmd":"bash scripts/test-a.sh"}}`,
		`{"tool_name":"Bash","tool_input":{"command":"","cmd":"bash scripts/test-a.sh"}}`, `{"tool_name":"Bash","tool_input":{"command":3}}`,
		`{"tool_name":"Bash","tool_input":{"command":"ls","cmd":3}}`, `{"tool_name":"Bash","tool_input":{"command":["x"]}}`,
		payloadOf(run) + payloadOf("ls"), payloadOf("ls") + payloadOf(run), payloadOf(run) + " 7", "7 " + payloadOf(run),
		payloadOf(run) + " {", payloadOf(run) + "\x00garbage", "\ufeff" + payloadOf(run),
		"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash scripts/test-a.sh \xff\xc3\"}}",
		"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash scripts/test-a.sh\n\"}}",
		`{"tool_name":"Bash","tool_input":{"command":"bash scripts/test-a.sh \ud800"}}`, payloadOf(run) + "\xff",
	} {
		out = append(out, call{group: "payload", payload: p})
	}
	variants := []string{
		"QUIET_RUN_BYPASS=1", "QUIET_RUN_BYPASS=0", "QUIET_RUN_BYPASS=true", "LANG=C", "LC_ALL=C", "LANG=en_US.UTF-8",
		"GUARD_UNWRAP_DEPTH=8", "GUARD_UNWRAP_DEPTH=x", "GUARD_UNWRAP_DEPTH=3", "GUARD_UNWRAP_CWD=unknown", "GUARD_UNWRAP_XKEPT=1",
		"GUARD_UNWRAP_NOSKIP=1", "GU_QUOTE_ARGS=1", "GUARD_EXPANSION_DEPTH=1",
	}
	texts := []string{
		"ls", run, "bash -c '" + run + "'", "echo bash -c '" + run + "'", "env A=1 " + run, `echo "x" 'bash' -c 'ls'`,
		"echo 'a`' \"`\" bash -c x", "xargs -I{} bash -c '" + run + "'", "while pgrep -f é.; do :; done # éx",
	}
	for _, v := range variants {
		for _, c := range texts {
			out = append(out, call{group: "environment", payload: payloadOf(c), env: []string{v}})
		}
	}
	for _, c := range texts {
		out = append(out, call{group: "environment", payload: payloadOf(c), noJQ: true})
		out = append(out, call{group: "environment", payload: payloadOf(c), jqFile: true})
		out = append(out, call{group: "environment", payload: payloadOf(c), noHome: true})
	}
	return out
}

type answer struct {
	code        int
	out, errOut string
}

type world struct {
	script, dir, home, jqHome, empty string
}

func newWorld(t testing.TB) world {
	t.Helper()
	base := t.TempDir()
	w := world{script: suite(t).Script, dir: base + "/work", home: base + "/house", jqHome: base + "/jqhouse", empty: base + "/empty"}
	for _, d := range []string{w.dir, w.home, w.jqHome, w.empty, base + "/tmp"} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(w.jqHome+"/.jq", nil, 0o600); err != nil {
		t.Fatal(err)
	}
	return w
}

func (w world) env(c call) []string {
	path, home := os.Getenv("PATH"), w.home
	if c.noJQ {
		path = w.empty
	}
	if c.jqFile {
		home = w.jqHome
	}
	env := []string{"PATH=" + path, "LANG=C.UTF-8", "LC_COLLATE=C", "TMPDIR=" + filepath.Dir(w.dir) + "/tmp", "PWD=" + w.dir}
	if !c.noHome {
		env = append(env, "HOME="+home)
	}
	return append(env, c.env...)
}

func (w world) shell(c call) (answer, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/bash", w.script)
	cmd.Dir, cmd.Env, cmd.Stdin = w.dir, w.env(c), strings.NewReader(c.payload)
	var out, errOut bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errOut
	err := cmd.Run()
	var exit *exec.ExitError
	if ctx.Err() != nil || (err != nil && !errors.As(err, &exit)) {
		return answer{}, errors.Join(ctx.Err(), err)
	}
	return answer{cmd.ProcessState.ExitCode(), out.String(), errOut.String()}, nil
}

func (w world) port(c call) (answer, error) {
	d, err := Check(guards.Input{Payload: []byte(c.payload), Env: w.env(c), Dir: w.dir, Script: w.script})
	a := answer{errOut: d.Message}
	if d.Refuse {
		a.code = 2
	}
	return a, err
}

func tree(t *testing.T, root string) []string {
	t.Helper()
	var out []string
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		out = append(out, path+" "+strconv.FormatInt(info.Size(), 10))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func TestCompareEverything(t *testing.T) {
	if !*compare {
		t.Skip("asked for with -compare")
	}
	calls := append(collected(t), made()...)
	var part, parts int
	if _, err := fmt.Sscanf(*shard, "%d/%d", &part, &parts); err != nil || part < 0 || part >= parts {
		t.Fatalf("-shard %q: want i/n", *shard)
	}
	var mine []call
	for at := part; at < len(calls); at += parts {
		mine = append(mine, calls[at])
	}
	w := newWorld(t)
	before := tree(t, filepath.Dir(w.dir))
	var equal, refused, different, unfinished int
	why := map[string]int{}
	var unanswered []string
	var mu sync.Mutex
	var wg sync.WaitGroup
	next := make(chan call)
	for range max(2, runtime.NumCPU()/2) {
		wg.Go(func() {
			for c := range next {
				got, err := w.port(c)
				start := time.Now()
				want, fail := w.shell(c)
				took := time.Since(start)
				mu.Lock()
				if took > 20*time.Second {
					t.Logf("slow %v: %.120q", took.Round(time.Second), c.payload)
				}
				switch {
				case fail != nil:
					unfinished++
					t.Errorf("the script did not finish: %v: %.200q", fail, c.payload)
				case errors.Is(err, guards.ErrNoAnswer):
					why[reason(c)]++
					unanswered = append(unanswered, strconv.Quote(c.payload[:min(len(c.payload), 160)]))
				case err != nil || got != want:
					if different++; different <= 6 {
						t.Errorf("answers differ (%s)\n input  %.300q\n env %v\n script %.400q\n go     %.400q\n err %v", c.group, c.payload, c.env, fmt.Sprint(want), fmt.Sprint(got), err)
					}
				default:
					equal++
					if want.code != 0 {
						refused++
					}
				}
				mu.Unlock()
			}
		})
	}
	deadline := time.Now().Add(7 * time.Minute)
	sent := 0
	for _, c := range mine {
		if time.Now().After(deadline) {
			break
		}
		next <- c
		sent++
	}
	close(next)
	wg.Wait()
	if after := tree(t, filepath.Dir(w.dir)); !slices.Equal(before, after) {
		t.Errorf("files were written\n before %v\n after  %v", before, after)
	}
	if sent < len(mine) || different > 0 {
		t.Errorf("not reached %d, different %d", len(mine)-sent, different)
	}
	slices.Sort(unanswered)
	for i, u := range unanswered {
		if i%max(1, len(unanswered)/3) == 0 {
			t.Logf("no answer: %s", u)
		}
	}
	t.Logf("PART %d/%d total=%d cases=%d equal=%d refused=%d noanswer=%d different=%d unfinished=%d notreached=%d why=%v",
		part, parts, len(calls), sent, equal, refused, len(unanswered), different, unfinished, len(mine)-sent, why)
}

func reason(c call) string {
	switch {
	case c.jqFile:
		return "jq-library"
	case strings.Contains(c.payload, `\u0000`):
		return "nul-byte"
	case len(c.payload) > maxArgument:
		return "long-nested-command"
	case strings.Contains(c.payload, "pgrep"):
		return "pgrep-pattern-or-character"
	case !ascii(c.payload) || strings.Contains(c.payload, `\u000b`) || strings.Contains(c.payload, `\f`):
		return "character-class"
	}
	return "other"
}

var eight = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	"cd docs && for f in a.txt b.txt c.txt; do echo \"== $f\"; grep -n alpha \"$f\" 2>/dev/null | head -5; done; " +
		"printf 'done\\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; " +
		"find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log",
	"set -o pipefail; n=$(ls scripts | wc -l); if [ \"$n\" -gt 3 ]; then echo \"many: $n\"; else echo few; fi; " +
		"sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s",
	"git commit -m \"feat(demo): add the sample file\"", "git push -u origin feat/demo-sample",
}

func TestEightLinesAreAnswered(t *testing.T) {
	w := newWorld(t)
	for i, text := range eight {
		got, err := w.port(call{payload: payloadOf(text)})
		if err != nil || got != (answer{}) {
			t.Errorf("line %d: %+v, %v", i+1, got, err)
		}
	}
}

func cpu() time.Duration {
	var total time.Duration
	for _, who := range []int{syscall.RUSAGE_SELF, syscall.RUSAGE_CHILDREN} {
		var u syscall.Rusage
		if syscall.Getrusage(who, &u) == nil {
			total += time.Duration(u.Utime.Nano() + u.Stime.Nano())
		}
	}
	return total
}

func TestProcessorTime(t *testing.T) {
	if !*measure {
		t.Skip("asked for with -measure")
	}
	w := newWorld(t)
	for i, text := range eight {
		c := call{payload: payloadOf(text)}
		before := cpu()
		for range 20 {
			if _, err := w.shell(c); err != nil {
				t.Fatal(err)
			}
		}
		script := cpu() - before
		before = cpu()
		for range 2000 {
			if _, err := w.port(c); err != nil {
				t.Fatal(err)
			}
		}
		port := cpu() - before
		t.Logf("line %d: script %.2f ms, Go %.3f ms processor time per call", i+1, float64(script.Microseconds())/20000, float64(port.Microseconds())/2e6)
	}
}
