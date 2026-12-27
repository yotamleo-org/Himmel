package bareqmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"himmel/core/internal/guards/scripttest"
	"io/fs"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"himmel/core/internal/guards"
)

var (
	random = flag.Int("random", 4000, "how many random commands to compare as well")
	seed   = flag.Uint64("seed", 1, "the choice of random commands")
	shard  = flag.Int("shard", 0, "which part of the suites' commands to compare")
	shards = flag.Int("shards", 1, "in how many parts the suites' commands are")
)

var eightLines = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	"cd docs && for f in a.txt b.txt c.txt; do echo \"== $f\"; grep -n alpha \"$f\" 2>/dev/null | head -5; done; " +
		"printf 'done\\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; " +
		"find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log",
	"set -o pipefail; n=$(ls scripts | wc -l); if [ \"$n\" -gt 3 ]; then echo \"many: $n\"; else echo few; fi; " +
		"sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s",
	"git commit -m \"feat(demo): [sample] add the sample file\"",
	"git push -u origin feat/demo-sample",
}

type sample struct {
	payload string
	env     []string
}

type answer struct {
	code           int
	stdout, stderr string
}

func scriptFile(tb testing.TB) string {
	tb.Helper()
	path, err := filepath.Abs("../../../.." + scriptPath)
	if err != nil {
		tb.Fatal(err)
	}
	return path
}

type world struct{ base, script string }

func newWorld(tb testing.TB) world {
	tb.Helper()
	base, err := filepath.EvalSymlinks(tb.TempDir())
	if err != nil {
		tb.Fatal(err)
	}
	for _, d := range []string{"house", "tmp", "work"} {
		if err := os.Mkdir(filepath.Join(base, d), 0o700); err != nil {
			tb.Fatal(err)
		}
	}
	for _, f := range []string{"tmux", "screen", "qmd", "a"} {
		if err := os.WriteFile(filepath.Join(base, "work", f), nil, 0o600); err != nil {
			tb.Fatal(err)
		}
	}
	return world{base, scriptFile(tb)}
}

func (w world) input(s sample) guards.Input {
	env := append([]string{
		"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "LC_COLLATE=C",
		"HOME=" + w.base + "/house", "TMPDIR=" + w.base + "/tmp",
	}, s.env...)
	return guards.Input{Payload: []byte(s.payload), Env: env, Dir: w.base + "/work", Script: w.script}
}

func (w world) shell(tb testing.TB, s sample) (answer, bool) {
	tb.Helper()
	in := w.input(s)
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", w.script)
	cmd.Dir, cmd.Env, cmd.Stdin = in.Dir, in.Env, bytes.NewReader(in.Payload)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	if ctx.Err() != nil {
		return answer{}, false
	}
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		tb.Errorf("the script did not run: %v", err)
		return answer{}, false
	}
	return answer{cmd.ProcessState.ExitCode(), stdout.String(), stderr.String()}, true
}

// local is Go's answer, or the reason it gives none.
func (w world) local(s sample) (answer, string) {
	d, err := Check(w.input(s))
	if errors.Is(err, guards.ErrNoAnswer) {
		return answer{}, strings.TrimPrefix(err.Error(), guards.ErrNoAnswer.Error()+": ")
	}
	if err != nil {
		return answer{code: -1, stderr: err.Error()}, ""
	}
	a := answer{stderr: d.Message}
	if d.Refuse {
		a.code = 2
	}
	return a, ""
}

func files(tb testing.TB, root string) []string {
	tb.Helper()
	var out []string
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		out = append(out, fmt.Sprint(path, " ", info.Size()))
		return nil
	})
	if err != nil {
		tb.Fatal(err)
	}
	return out
}

func short(s string) string {
	if len(s) > 500 {
		return s[:250] + " … " + s[len(s)-250:]
	}
	return s
}

func compare(t *testing.T, label string, samples []sample) {
	t.Helper()
	w := newWorld(t)
	before := files(t, w.base)
	var mu sync.Mutex
	var equal, refused, different, silent int
	classes := map[string]int{}
	next := make(chan sample)
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			for s := range next {
				got, reason := w.local(s)
				var want answer
				ran := true
				if reason == "" {
					want, ran = w.shell(t, s)
				}
				mu.Lock()
				switch {
				case reason != "":
					classes[reason]++
				case !ran:
					silent++
				case got == want:
					equal++
					if got.code != 0 {
						refused++
					}
				default:
					different++
					if different <= 15 {
						t.Errorf("answers differ\n input  %q\n env    %v\n script %d %q %q\n go     %d %q",
							short(s.payload), s.env, want.code, want.stdout, short(want.stderr), got.code, short(got.stderr))
					}
				}
				mu.Unlock()
			}
		})
	}
	for _, s := range samples {
		next <- s
	}
	close(next)
	wg.Wait()
	if different > 0 {
		t.Errorf("%d answers differ", different)
	}
	if silent > equal+different {
		t.Errorf("the script gave no answer in %d cases, so they were not compared", silent)
	}
	if after := files(t, w.base); !slices.Equal(before, after) {
		t.Errorf("files changed\n before %v\n after  %v", before, after)
	}
	none := 0
	names := make([]string, 0, len(classes))
	for name, n := range classes {
		none += n
		names = append(names, fmt.Sprintf("%s=%d", name, n))
	}
	slices.Sort(names)
	t.Logf("%s: cases %d, equal %d (refused %d), no answer %d {%s}, different %d, script silent %d",
		label, len(samples), equal, refused, none, strings.Join(names, ", "), different, silent)
}

func payload(tool, command string) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": tool, "tool_input": map[string]string{"command": command}}); err != nil {
		panic(err)
	}
	return b.String()
}

func commands(list []string) []sample {
	seen := map[string]bool{}
	var out []sample
	for _, c := range list {
		if !seen[c] {
			seen[c] = true
			out = append(out, sample{payload: payload("Bash", c)})
		}
	}
	return out
}

var literal = regexp.MustCompile(`'([^']*)'|"((?:[^"\\]|\\.)*)"`)

// suiteCommands is every quoted string of the hooks' suites, and every command
// the other ports keep as data.
func suiteCommands(t *testing.T) []string {
	t.Helper()
	var out []string
	suites, err := filepath.Glob("../../../../scripts/hooks/test-*.sh")
	if err != nil || len(suites) == 0 {
		t.Fatal("no suites", err)
	}
	unescape := strings.NewReplacer(`\"`, `"`, `\\`, `\`, `\$`, `$`, "\\`", "`")
	for _, file := range suites {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		own := strings.HasSuffix(file, "test-block-bare-qmd-query.sh")
		for line := range strings.SplitSeq(string(raw), "\n") {
			for _, m := range literal.FindAllStringSubmatch(line, -1) {
				text := m[1] + unescape.Replace(m[2])
				if own || strings.ContainsAny(text, " |;$`") {
					out = append(out, text)
				}
			}
		}
	}
	others, err := filepath.Glob("../*/testdata/cases.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for _, file := range others {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for line := range strings.SplitSeq(string(raw), "\n") {
			var c struct {
				Command string `json:"command"`
			}
			if line != "" && json.Unmarshal([]byte(line), &c) == nil && c.Command != "" {
				out = append(out, c.Command)
			}
		}
	}
	return out
}

// Pieces around each branch: program positions, wrappers, expansions, quoting,
// bound variables, functions, aliases and heredocs.
var (
	heads = []string{
		"", "ls; ", "a && ", "a | ", "(", "{ ", "echo ", "sudo ", "sudo -u x ", "timeout -k 5 60 ", "env A=1 ", "if ", "! ",
		"x=1; ", "x=$(y); ", "read v; ", "for w in a; do ", "mapfile -t m; ", "printf -v p %s a; ", "function f { tmux; }; ",
		"g () { $(h); }; ", "i() { ls; }; ", "alias k=tmux; ", "alias l=ls m=a_b_screen; ", "alias n='$z'; ", "cat <<E\n", "cat <<< a; ",
		"echo \"", "echo '", "a\\\n", "# c\n", "echo $((1+2)); ", "R=/bin/ls; ", "V=; ", "p=\"a b\"; ", "q='s&t'; ",
	}
	programsUnderTest = []string{
		"$x", "${x}", "${x:-ls}", "${x:=tm}ux", "${x:+a}", "${x}ls", "$x/bin/ls", "${x}/tmux", "$x/*", "$(y)", "$(y)/ls", "`y`",
		"`y`/screen", "t*", "tm?x", "[t]mux", "/usr/bin/s*n", "pw??", "power*.exe", "[!a]creen", "a*", "$v", "${w}", "$p", "$m",
		"f", "g", "i", "k", "l", "n", "$R", "$V ls", "${!x}", "${x[@]}", "$1", "$@", "$x:t", "$x[1,-3]", "${(P)x}", "${x#a}",
		"${x/a/b}", "${x-$(y)}", "${x:-'}'}", "${x:-\"a b\"}", "\\$x", "'$x'", "\"$x\"", "\"$(y)\"", "a$'b'", "$\"c\"", "qmd",
		"ls", "l''s", "l\"\"s", "''", "\"\"", "$((1))", "$((a))", "$((1)", "a#b", "<(y)", ">(y)", "$x>f", "2>f $x", "-v", "$x -v y",
		"${a:-${b:-c}}", "${a:-1}${b:-2}${c:-3}${d:-4}${e:-5}${f:-6}", "\\", "a\\ b", "x=(a b)", "$x\x01", "é$x", "$xé",
	}
	rests = []string{
		"", " a", " \"$x\"", " | grep a", "; ls", " && b", "\n", "\nE\n", " \\\n b", "'", "\"", "\")", ")", " }", " `", " $(", " # $x",
		" *.go", " [a]", " 2>&1", " > f", " <<E\n$x\nE",
	}
)

func made() []string {
	var out []string
	for _, h := range heads {
		for _, p := range programsUnderTest {
			out = append(out, h+p)
		}
	}
	for _, p := range programsUnderTest {
		for _, r := range rests {
			out = append(out, p+r)
		}
	}
	long := strings.Repeat("echo step; ", 1600)
	return append(out,
		long+"$x", long+"ls", long+"t*", "echo "+strings.Repeat("a", 200000), "echo $"+strings.Repeat("a", 20000),
		strings.Repeat("$(", 7)+"ls"+strings.Repeat(")", 7), strings.Repeat("`", 9), strings.Repeat("${a:-", 8)+"b"+strings.Repeat("}", 8),
		"echo "+strings.Repeat("\"", 3), "a=b; "+strings.Repeat("a=$a ", 80), strings.Repeat("a=1; ", 70)+"echo $a",
		"ls \t\r\n", "ls \u00a0 x", "ls \u0903 $x", "ls \x7f $x", "a\x00b", "", " ", "\n", "$", "$$", "$ ", "a $\"", "git log --format=%H|cat")
}

func randomCommands() []string {
	words := slices.Concat(heads, programsUnderTest, rests)
	r := rand.New(rand.NewPCG(*seed, 1))
	glue := []string{"", " ", " ", "; ", " | ", "\n", "'", "\"", " $(", ")", "`", "=", "/", "}", "{", "\\", "<", ">", "&", "*", "?", "[", "]", "$", "#", "-"}
	out := make([]string, *random)
	for i := range out {
		var b strings.Builder
		for range 1 + r.IntN(6) {
			b.WriteString(glue[r.IntN(len(glue))])
			b.WriteString(words[r.IntN(len(words))])
		}
		out[i] = b.String()
	}
	return out
}

func inputs() []sample {
	raw := []string{
		"", " ", "\n\t ", "{", "}", "null", "false", "true", "1", `"a"`, "[]", "{}", "{}{}", `{"tool_input":null}`,
		`{"tool_input":1}`, `{"tool_input":{}}`, `{"tool_input":{"command":1}}`, `{"tool_input":{"command":null,"cmd":"ls $x"}}`,
		`{"tool_input":{"cmd":"$x"}}`, `{"tool_name":null,"tool_input":{"command":"$x"}}`, `{"tool_name":"Read","tool_input":{"command":"$x"}}`,
		`{"tool_name":"Bash\r","tool_input":{"command":"$x"}}`, `{"tool_name":"Bash","tool_input":{"command":""}}`,
		`{"tool_name":"Bash"}`, `{"tool_name":["a"],"tool_input":{"command":"$x"}}`, `{"tool_name":"Bash","tool_input":{"command":"a\u0000b"}}`,
		`{"tool_input":{"command":"$x"}}{"tool_input":{"command":"ls"}}`, `{"tool_input":{"command":"ls"}} x`,
		"\ufeff" + `{"tool_input":{"command":"ls"}}`, `{"tool_input":{"command":"ls"}}` + "\x00{", "{\"tool_input\":{\"command\":\"ls \xff $x\"}}",
		`{"tool_name":"Bash","tool_input":{"command":"ls\n\n"}}`, "\u00a0",
	}
	var out []sample
	for _, p := range raw {
		out = append(out, sample{payload: p})
	}
	for _, env := range []string{
		"QMD_UNBOUNDED_OK=1", "QMD_UNBOUNDED_OK=0", "GUARD_EXPANSION_DEPTH=3", "GUARD_EXPANSION_DEPTH=4", "GUARD_EXPANSION_DEPTH=x",
		"GUARD_EXPANSION_DEPTH=09", "LANG=C", "LC_ALL=POSIX", "PATH=/nonexistent", "HOME=",
	} {
		for _, c := range []string{"ls", "$x", "${x:-a} b", "t* a", "qmd query x"} {
			out = append(out, sample{payload("Bash", c), []string{env}})
		}
	}
	return out
}

func TestSameAnswerAsScript(t *testing.T) {
	compare(t, "input shapes", scripttest.Sample(inputs()))
	compare(t, "made forms", scripttest.Sample(commands(made())))
}

func TestSameAnswerOnSuiteCommands(t *testing.T) {
	if testing.Short() {
		t.Skip("long")
	}
	if *shard < 0 || *shard >= *shards {
		t.Fatalf("shard %d of %d", *shard, *shards)
	}
	var mine []sample
	for i, s := range commands(suiteCommands(t)) {
		if i%*shards == *shard {
			mine = append(mine, s)
		}
	}
	compare(t, fmt.Sprintf("suite forms %d of %d", *shard, *shards), scripttest.Sample(mine))
}

func TestSameAnswerOnRandomCommands(t *testing.T) {
	if testing.Short() {
		t.Skip("long")
	}
	compare(t, "random forms", scripttest.Sample(commands(randomCommands())))
}

func TestEightCommandLines(t *testing.T) {
	compare(t, "eight lines", commands(eightLines))
	w := newWorld(t)
	for i, c := range eightLines {
		_, reason := w.local(sample{payload: payload("Bash", c)})
		t.Logf("line %d: %s", i+1, map[bool]string{true: "answered in Go", false: "no answer: " + reason}[reason == ""])
		if reason != "" {
			t.Errorf("line %d has no answer: %s", i+1, reason)
		}
	}
}

func BenchmarkLines(b *testing.B) {
	w := newWorld(b)
	used := func() time.Duration {
		var total time.Duration
		for _, who := range []int{syscall.RUSAGE_SELF, syscall.RUSAGE_CHILDREN} {
			var u syscall.Rusage
			if syscall.Getrusage(who, &u) == nil {
				total += time.Duration(u.Utime.Nano() + u.Stime.Nano())
			}
		}
		return total
	}
	for i, c := range eightLines {
		s := sample{payload: payload("Bash", c)}
		for _, way := range []string{"script", "go"} {
			b.Run(fmt.Sprintf("line%d/%s", i+1, way), func(b *testing.B) {
				before := used()
				for b.Loop() {
					if way == "go" {
						w.local(s)
					} else if _, ran := w.shell(b, s); !ran {
						b.Fatal("the script gave no answer")
					}
				}
				b.ReportMetric(float64((used()-before).Microseconds())/float64(b.N), "cpu-us/command")
			})
		}
	}
}
