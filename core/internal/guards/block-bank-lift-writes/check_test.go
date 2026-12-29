package banklift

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
	"strconv"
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
	h := house{root: root, home: root + "/home", repo: root + "/repo", script: checkout + "/scripts/hooks/block-bank-lift-writes.sh"}
	h.env = []string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "LC_COLLATE=C", "HOME=" + h.home, "PWD=" + h.repo}
	for _, name := range []string{"home/.himmel/state/usage-lift.json", "repo/README.md", "repo/docs/a.txt", "repo/out.log", "repo/scripts/lib/usage-lift.sh"} {
		if err := os.MkdirAll(filepath.Dir(root+"/"+name), 0o700); err != nil {
			tb.Fatal(err)
		}
		if err := os.WriteFile(root+"/"+name, []byte("alpha\n"), 0o600); err != nil {
			tb.Fatal(err)
		}
	}
	for link, to := range map[string]string{
		"repo/alias": h.home + "/.himmel/state/usage-lift.json", "repo/statedir": h.home + "/.himmel/state",
		"repo/plainlink": h.repo + "/out.log", "home/himmel": h.home + "/.himmel",
	} {
		if err := os.Symlink(to, root+"/"+link); err != nil {
			tb.Fatal(err)
		}
	}
	if err := os.Link(root+"/home/.himmel/state/usage-lift.json", root+"/repo/twin"); err != nil {
		tb.Fatal(err)
	}
	return h
}

func (h house) call(tool, cwd string, input map[string]string) []byte {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": tool, "cwd": cwd, "tool_input": input}); err != nil {
		panic(err)
	}
	return b.Bytes()
}

func (h house) payload(command string) []byte {
	return h.call("Bash", h.repo, map[string]string{"command": command})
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
	read := func(pattern string) [][]byte {
		files, err := filepath.Glob(pattern)
		if err != nil || len(files) == 0 {
			tb.Fatalf("nothing at %s: %v", pattern, err)
		}
		var all [][]byte
		for _, f := range files {
			data, err := os.ReadFile(f)
			if err != nil {
				tb.Fatal(err)
			}
			all = append(all, data)
		}
		return all
	}
	for _, data := range read("../../../../scripts/hooks/test-*.sh") {
		for _, m := range quoted.FindAllStringSubmatch(string(data), -1) {
			out = append(out, m[1]+strings.ReplaceAll(m[2], `\"`, `"`))
		}
	}
	for _, data := range read("../*/testdata/cases.jsonl") {
		lines := bufio.NewScanner(bytes.NewReader(data))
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
	"bash -c '%s'", "sh -c \"%s\"", "eval %s", "timeout 5 %s", "env A=1 %s", "env -S '%s'", "xargs %s", "sudo %s",
	"cat <<EOF\n%s\nEOF\n", "cat <<'EOF'\n%s\nEOF\n", "git commit -m \"$(cat <<'EOF'\n%s\nEOF\n)\"", "echo '%s' | bash",
	"echo %s", "%s # note", "# %s", "%s\r\n", "%s é →", "%s \x01", "X=1 %s", "X=$(true)b %s", "echo $(true) %s", "%s <<< x", "{x}>f %s",
}

var seeds = []string{
	"", " ", "\n", "ls", "ls *", "git status", "echo hi > out.txt", "echo hi > alias", "echo hi >> twin", "echo hi > plainlink",
	"echo hi > statedir/x", "echo hi > statedir/usage-lift.json", "echo x > ~/.himmel/state/usage-lift.json", "echo x > $HOME/himmel/state/$f",
	"echo x > \"$f\"", "echo x > statedir/$f", "cd ~/.himmel/state && echo x > \"$f\"", "echo x > ~/.himmel/state/*.json",
	"echo x > u*.json", "echo x > ../x", "tee alias", "tee twin", "tee notes", "touch statedir", "cp x ~", "cp x .", "mv a alias",
	"ln -s ~/.himmel/state s", "sed -i s/a/b/ alias", "sed 'w alias' x", "sed -n 'w twin' x", "sed -n 1p alias", "sed -e p -e 'w alias'",
	"sed -ni p alias", "dd of=alias", "sort -o alias x", "sort -oalias x", "sort x --output=twin", "sort x --outp alias", "curl -so alias x",
	"cat -o alias", "find . -name x -o -name y", "awk '{print}' x", "awk -v a=1 '{print}' alias", "awk -f p.awk", "awk '{print > \"alias\"}'",
	"python3 alias", "node x.js", "bash scripts/lib/usage-lift.sh set 1", "bash scripts/lib/usage-lift.sh show", "./u*.sh set",
	"./[u]sage-lift.sh s?t", "a=set; ./x.sh $a", "source scripts/lib/us\"\"age-lift.sh set", "$'\\x62ash' x", "echo 'unclosed", "echo )",
	"a ;; b", "echo x >| alias", "echo x &> twin", "exec 3>alias", "echo x >& alias", "cat < alias", "cat <> alias", "echo ${x:->alias}",
	"[[ a > alias ]]", "echo $((1>2))", "cat <<X\n$(tee alias)\nX\n", "cat <<X\n`tee twin`\nX\n", "case x in x) tee alias;; esac",
	"f() { tee alias; }; f", "coproc tee alias", "! tee alias", "nohup tee alias", "TEE alias", "/usr/bin/tee alias", "\\tee alias",
	"t\"\"ee alias", "tee al\\\nias", strings.Repeat("echo step; ", 700) + "ls", strings.Repeat("a", 9000),
}

func payloads(tb testing.TB, h house) [][]byte {
	tb.Helper()
	all := slices.Concat(measured, seeds)
	for _, seed := range slices.Concat(seeds, measured) {
		if len(seed) < 600 {
			for _, shape := range shapes {
				all = append(all, strings.Replace(shape, "%s", seed, 1))
			}
		}
	}
	all = append(all, harvested(tb)...)
	slices.Sort(all)
	var out [][]byte
	for _, c := range slices.Compact(all) {
		out = append(out, h.payload(c))
	}
	for _, c := range seeds[:40] {
		out = append(out, h.call("Bash", h.home+"/.himmel/state", map[string]string{"command": c}))
		out = append(out, h.call("Bash", h.home+"/.himmel", map[string]string{"command": c}))
	}
	for _, path := range []string{"", "x", "alias", "twin", "plainlink", "statedir", "statedir/x", "usage-lift.json", "out.log", "docs/a.txt", h.home, h.home + "/.himmel", "~/x", "a*b", "../x", "$x"} {
		for _, tool := range []string{"Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch", "Read"} {
			out = append(out,
				h.call(tool, h.repo, map[string]string{"file_path": path}),
				h.call(tool, h.repo, map[string]string{"notebook_path": path}))
		}
	}
	for _, b := range []string{
		"", " ", "{", "null", "[]", "\"x\"", `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":"ls"}`,
		`{"tool_name":"Bash","tool_input":{"command":1}}`, `{"tool_name":7,"tool_input":{"command":"ls"}}`,
		`{"tool_input":{"command":"ls"}}`, `{"tool_name":"Bash","cwd":1,"tool_input":{"command":"ls"}}`,
		`{"tool_name":"Bash","tool_input":{"command":"ls"}}{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":{"command":"a\u0000b"}}`,
		"{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls \xff\"}}", "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}\x00x",
	} {
		out = append(out, []byte(b))
	}
	return out
}

func TestSameAnswerAsScript(t *testing.T) {
	h := newHouse(t)
	before := h.files(t)
	cases := payloads(t, h)
	if part, of, ok := strings.Cut(os.Getenv("GUARD_PART"), "/"); ok {
		i, first := strconv.Atoi(part)
		n, second := strconv.Atoi(of)
		if first != nil || second != nil || n < 1 || i < 0 || i >= n {
			t.Fatalf("GUARD_PART=%q", os.Getenv("GUARD_PART"))
		}
		kept := cases[:0]
		for at, p := range cases {
			if at%n == i {
				kept = append(kept, p)
			}
		}
		cases = kept
	}
	cases = scripttest.Sample(cases)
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
	for _, p := range cases {
		next <- p
	}
	close(next)
	wg.Wait()
	none := 0
	for _, n := range classes {
		none += n
	}
	t.Logf("cases %d, equal %d, no answer %d, different %d", len(cases), equal, none, different)
	t.Logf("no answer by class: %v", classes)
	if equal == 0 {
		t.Errorf("no case was compared with the script")
	}
	for _, c := range measured {
		_, err := Check(h.input(h.payload(c)))
		t.Logf("measured line, Go answers %v: %.60q %v", err == nil, c, err)
	}
	if after := h.files(t); after != before {
		t.Errorf("files changed\n before %s\n after %s", before, after)
	}
}

func TestSameAnswerForASedLoneDash(t *testing.T) {
	h := newHouse(t)
	p := h.payload("sed - 'w alias' x")
	code, _, _ := h.shell(t, p)
	if _, err := Check(h.input(p)); code != 2 || !errors.Is(err, guards.ErrNoAnswer) {
		t.Errorf("the script exits %d, Go gives %v", code, err)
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
