package prcheck

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"himmel/core/internal/guards/scripttest"
	"io/fs"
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

type house struct {
	root, home, repo, script string
	env                      []string
}

func newHouse(tb testing.TB) house {
	tb.Helper()
	checkout, err := filepath.Abs("../../../..")
	if err != nil {
		tb.Fatal(err)
	}
	root, err := filepath.EvalSymlinks(tb.TempDir())
	if err != nil {
		tb.Fatal(err)
	}
	h := house{root: root, home: root + "/home", repo: root + "/repo", script: checkout + "/scripts/hooks/guard-pr-check-literal.sh"}
	h.env = []string{
		"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "LC_COLLATE=C", "HOME=" + h.home, "PWD=" + h.repo,
		"HIMMEL_REPO=" + h.repo, "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
	}
	for _, name := range []string{"home/.keep", "repo/README.md", "repo/docs/a.txt", "repo/scripts/cr/pr-check-context.sh", "repo/scripts/cr/cr-scores.sh", "repo/go.sh"} {
		if err := os.MkdirAll(filepath.Dir(root+"/"+name), 0o700); err != nil {
			tb.Fatal(err)
		}
		if err := os.WriteFile(root+"/"+name, []byte("alpha\n"), 0o600); err != nil {
			tb.Fatal(err)
		}
	}
	git := exec.Command("git", "init", "-q")
	git.Dir, git.Env = h.repo, h.env
	if out, err := git.CombinedOutput(); err != nil {
		tb.Fatalf("git init: %v\n%s", err, out)
	}
	return h
}

func (h house) payload(command string) []byte {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": "Bash", "cwd": h.repo, "tool_input": map[string]string{"command": command}}); err != nil {
		panic(err)
	}
	return b.Bytes()
}

func (h house) input(payload []byte) guards.Input {
	return guards.Input{Payload: payload, Env: h.env, Dir: h.repo, Script: h.script}
}

func (h house) shell(tb testing.TB, payload []byte) (code int, stdout, stderr string) {
	tb.Helper()
	cmd := exec.Command("bash", h.script)
	cmd.Dir, cmd.Env, cmd.Stdin = h.repo, h.env, bytes.NewReader(payload)
	var out, said bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &said
	err := cmd.Run()
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		tb.Errorf("the script did not run: %v", err)
	}
	return cmd.ProcessState.ExitCode(), out.String(), said.String()
}

func (h house) files(tb testing.TB) string {
	tb.Helper()
	var b strings.Builder
	err := filepath.WalkDir(h.root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		fmt.Fprintln(&b, path, info.Mode(), info.Size(), info.ModTime().UnixNano())
		return nil
	})
	if err != nil {
		tb.Fatal(err)
	}
	return b.String()
}

var measured = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	"cd docs && for f in a.txt b.txt c.txt; do echo \"== $f\"; grep -n alpha \"$f\" 2>/dev/null | head -5; done; " +
		"printf 'done\\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; " +
		"find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log",
	"set -o pipefail; n=$(ls scripts | wc -l); if [ \"$n\" -gt 3 ]; then echo \"many: $n\"; else echo few; fi; " +
		"sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s",
	"git commit -m \"feat(demo): [demo 1] add the sample file\"",
	"git push -u origin feat/demo-1-sample",
}

var quoted = regexp.MustCompile(`'([^'\n]{2,400})'|"((?:[^"\\\n]|\\.){2,400})"`)

func harvested(tb testing.TB) []string {
	tb.Helper()
	var out []string
	read := func(pattern string) []string {
		files, err := filepath.Glob(pattern)
		if err != nil || len(files) == 0 {
			tb.Fatalf("nothing at %s: %v", pattern, err)
		}
		return files
	}
	whole := func(path string) []byte {
		data, err := os.ReadFile(path)
		if err != nil {
			tb.Fatal(err)
		}
		return data
	}
	for _, f := range read("../../../../scripts/hooks/fixtures/guard-pr-check-literal-cmdpos/*.cmd") {
		out = append(out, string(whole(f)))
	}
	for _, f := range read("../../../../scripts/hooks/test-*.sh") {
		for _, m := range quoted.FindAllStringSubmatch(string(whole(f)), -1) {
			out = append(out, m[1]+strings.ReplaceAll(m[2], `\"`, `"`))
		}
	}
	for _, f := range read("../*/testdata/cases.jsonl") {
		lines := bufio.NewScanner(bytes.NewReader(whole(f)))
		lines.Buffer(nil, 16<<20)
		for lines.Scan() {
			var c struct {
				Command string `json:"command"`
			}
			if err := json.Unmarshal(lines.Bytes(), &c); err != nil {
				tb.Fatal(err)
			}
			if c.Command != "" {
				out = append(out, c.Command)
			}
		}
	}
	return out
}

var shapes = []string{
	"%s", "  %s  ", "%s;", "%s && echo ok", "true || %s", "%s | head -3", "(%s)", "{ %s; }", "echo \"$(%s)\"", "echo `%s`",
	"cat <(%s)", "if true; then %s; fi", "for f in *; do %s; done", "%s \\\n -v", "%s >/dev/null 2>&1", "%s > out.txt",
	"bash -c '%s'", "sh -c \"%s\"", "eval %s", "timeout 5 %s", "env A=1 %s", "env -S '%s'", "xargs %s", "rtk proxy %s",
	"cat <<EOF\n%s\nEOF\n", "cat <<'EOF'\n%s\nEOF\n", "git commit -m \"$(cat <<'EOF'\n%s\nEOF\n)\"", "git commit -m '%s'",
	"echo %s", "%s # note", "# %s", "%s\r\n", "%s é →", "%s \x01\x7f", "X=1 %s", "%s <<< x", "%s | tee log", "%s *", "%s {a,b}", "%s [x]",
}

var seeds = []string{
	"", " ", "\n", "ls", "ls *", "git status", "git log --format=%H", "git -C sub status --short", "git -c core.pager=less log",
	"git -c core.pager=$X log", "git -c alias.x='!sh' x", "git config user.name \"$n\"", "git config core.editor $E",
	"git log -O$x", "git grep -Ovim foo", "git bisect run x", "git rebase -x make", "git commit -m msg file $X",
	"git commit -F $f", "git tag -a v1 -m \"$v\"", "git fetch --upload-pack=x o", "git diff --ext-diff", "git log --output=$f",
	"git foo -x", "git $sub", "git --git-dir=$d log", "git-log $x", "GIT_PAGER=x git log", "PAGER=cat git log",
	"printf -v GIT_EDITOR x; git commit", "git --config-env=core.pager=X log", "$CMD \"$x\"", "./a*.sh b?", "[ -n \"$x\" ]",
	"bash scripts/cr/pr-check-context.sh", "bash scripts//cr/./cr-scores.sh", "cd scripts/cr && bash cr-scores.sh",
	"cd scripts; cd cr; ./*.sh", "d=scripts/cr; bash $d/cr-scores.sh", "bash $X/go.sh", "bash *.sh", "bash g?.sh", "bash [g]o.sh",
	"bash g{o,x}.sh", "bash x/go.sh", "bash go.sh*", "ls c*r", "bash c\"\"r/cr-scores.sh", "bash c\\\nr/x.sh",
	"bash \"$HIMMEL_REPO/scripts/cr/cr-scores.sh\"", "$'\\x62ash' x", "echo ${x[(]}", "ls *(.)", "echo =ls", "echo 'unclosed",
	"echo )", "a ;; b", "echo \"$(echo \"$(echo x)\")\"", strings.Repeat("echo step; ", 700) + "ls *", strings.Repeat("a", 9000),
}

func commands(tb testing.TB) []string {
	tb.Helper()
	all := slices.Concat(measured, seeds)
	for _, seed := range seeds {
		if len(seed) < 200 {
			for _, shape := range shapes {
				all = append(all, strings.Replace(shape, "%s", seed, 1))
			}
		}
	}
	for _, shape := range shapes {
		for _, m := range measured {
			all = append(all, strings.Replace(shape, "%s", m, 1))
		}
	}
	all = append(all, harvested(tb)...)
	slices.Sort(all)
	return slices.Compact(all)
}

var broken = []string{
	"", " ", "{", "null", "[]", "\"x\"", `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":"ls"}`,
	`{"tool_name":"Bash","tool_input":{"command":1}}`, `{"tool_name":"Read","tool_input":{"command":"x"}}`,
	`{"tool_name":7,"tool_input":{"command":"ls"}}`, `{"tool_input":{"command":"ls"}}`,
	`{"tool_name":"Bash","tool_input":{}}`, `{"tool_name":"Bash","cwd":"/x/scripts/cr","tool_input":{"command":""}}`,
	`{"tool_name":"Bash","tool_input":{"command":"ls"}}{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":{"command":"a\u0000b"}}`,
	"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls \xff\"}}", "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}\x00x",
}

func TestSameAnswerAsScript(t *testing.T) {
	h := newHouse(t)
	before := h.files(t)
	var payloads [][]byte
	for _, c := range commands(t) {
		payloads = append(payloads, h.payload(c))
	}
	for _, b := range broken {
		payloads = append(payloads, []byte(b))
	}
	var mu sync.Mutex
	var equal, different int
	classes := map[string]int{}
	next := make(chan []byte)
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			for p := range next {
				d, err := Check(h.input(p))
				if errors.Is(err, guards.ErrNoAnswer) {
					mu.Lock()
					classes[err.Error()]++
					mu.Unlock()
					continue
				}
				code, stdout, stderr := h.shell(t, p)
				mu.Lock()
				if err == nil && !d.Refuse && d.Message == "" && code == 0 && stdout == "" && stderr == "" {
					equal++
				} else {
					different++
					if different <= 40 {
						t.Errorf("answers differ\n input %.600q\n script %d %q %.600q\n go %v %q %v", p, code, stdout, stderr, d.Refuse, d.Message, err)
					}
				}
				mu.Unlock()
			}
		})
	}
	payloads = scripttest.Sample(payloads)
	for _, p := range payloads {
		next <- p
	}
	close(next)
	wg.Wait()
	none := 0
	for _, n := range classes {
		none += n
	}
	t.Logf("cases %d, equal %d, no answer %d, different %d", len(payloads), equal, none, different)
	t.Logf("no answer by class: %v", classes)
	for _, c := range measured {
		_, err := Check(h.input(h.payload(c)))
		t.Logf("measured line, Go answers %v: %.60q %v", err == nil, c, err)
	}
	if after := h.files(t); after != before {
		t.Errorf("files changed\n before %s\n after %s", before, after)
	}
}

/** TestPathVariableStartGetsNoAnswer: the script rewrites such a command before it reads it, so the script decides. */
func TestPathVariableStartGetsNoAnswer(t *testing.T) {
	h := newHouse(t)
	if _, err := Check(h.input(h.payload(`d=/srv/repo; ls "$d"`))); !errors.Is(err, guards.ErrNoAnswer) {
		t.Errorf("Go answers itself: %v", err)
	}
}

/** TestBuiltGitWordGetsNoAnswer: a git word with a variable in it is not read as git, so the script decides. */
func TestBuiltGitWordGetsNoAnswer(t *testing.T) {
	h := newHouse(t)
	for _, c := range []string{`git${x} log`, `gi${x}t status`, `git log ${a-b}`} {
		if _, err := Check(h.input(h.payload(c))); !errors.Is(err, guards.ErrNoAnswer) {
			t.Errorf("Go answers %q itself: %v", c, err)
		}
	}
}

func used(tb testing.TB) time.Duration {
	tb.Helper()
	var total time.Duration
	for _, who := range []int{syscall.RUSAGE_SELF, syscall.RUSAGE_CHILDREN} {
		var u syscall.Rusage
		if err := syscall.Getrusage(who, &u); err != nil {
			tb.Fatal(err)
		}
		total += time.Duration(u.Utime.Nano() + u.Stime.Nano())
	}
	return total
}

func TestCostPerMeasuredLine(t *testing.T) {
	h := newHouse(t)
	const rounds = 30
	for _, c := range measured {
		p := h.payload(c)
		start := used(t)
		for range rounds {
			h.shell(t, p)
		}
		middle := used(t)
		for range rounds * 100 {
			if _, err := Check(h.input(p)); err != nil && !errors.Is(err, guards.ErrNoAnswer) {
				t.Fatal(err)
			}
		}
		t.Logf("cpu per call: script %v, go %v: %.60q", (middle-start)/rounds, (used(t)-middle)/(rounds*100), c)
	}
}
