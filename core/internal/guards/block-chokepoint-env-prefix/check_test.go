package envprefix

import (
	"bytes"
	"encoding/json"
	"errors"
	"himmel/core/internal/guards/scripttest"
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

type row struct {
	from, tool, command, raw string
	env                      []string
}

type answer struct {
	code        int
	out, errOut string
}

var costLines = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	`cd docs && for f in a.txt b.txt c.txt; do echo "== $f"; grep -n alpha "$f" 2>/dev/null | head -5; done; printf 'done\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log`,
	`set -o pipefail; n=$(ls scripts | wc -l); if [ "$n" -gt 3 ]; then echo "many: $n"; else echo few; fi; sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s`,
	`git commit -m "feat(demo): add the sample file"`, "git push -u origin feat/demo-sample",
}

var literal = regexp.MustCompile(`'([^'\n]{2,})'|"((?:[^"\\\n]|\\.){2,})"`)

var (
	wordRun = regexp.MustCompile(`[A-Za-z0-9]+`)
	keyword = regexp.MustCompile(`^(env|unset|export|eval|bash|sh|tail|head|scripts|cat|read|printf|declare|exec)$`)
)

const otherShapes = 1500

func shape(command string) string {
	return wordRun.ReplaceAllStringFunc(command, func(w string) string {
		if keyword.MatchString(w) {
			return w
		}
		return "a"
	})
}

func suiteRows(t *testing.T, repo string) []row {
	t.Helper()
	var files []string
	for _, pattern := range []string{"scripts/hooks/test-*.sh", "scripts/hooks/tests/*.sh", "scripts/guardrails/test-*.sh", "marketplace/plugins/*/hooks/test-*.sh"} {
		found, err := filepath.Glob(filepath.Join(repo, pattern))
		if err != nil {
			t.Fatal(err)
		}
		files = append(files, found...)
	}
	seen := map[string]bool{}
	var out, others []row
	for _, file := range files {
		text, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		from := "other suites"
		if strings.HasSuffix(file, "test-block-chokepoint-env-prefix.sh") {
			from = "own suite"
		}
		for _, m := range literal.FindAllStringSubmatch(string(text), -1) {
			command := m[1]
			if command == "" {
				command = strings.NewReplacer(`\"`, `"`, `\\`, `\`, `\$`, `$`).Replace(m[2])
			}
			key := command
			if from != "own suite" {
				key = shape(command)
			}
			if seen[key] || len(command) > 1500 {
				continue
			}
			seen[key] = true
			if from == "own suite" {
				out = append(out, row{from: from, tool: "Bash", command: command})
			} else {
				others = append(others, row{from: from, tool: "Bash", command: command})
			}
		}
	}
	t.Logf("other suites: %d shapes of command, at most %d taken", len(others), otherShapes)
	step := max(1, (len(others)+otherShapes-1)/otherShapes)
	for i := 0; i < len(others); i += step {
		out = append(out, others[i])
	}
	return out
}

var (
	heads = []string{"", "", "", "cd docs && ", "FOO=1 ", "ARMAUTOMERGE=1 ", "HIMMEL_REPO=/x ", "env ", "env -i ", "env -u ARMAUTOMERGE ", "env -S ", "unset ARMAUTOMERGE; ", "export ARMAUTOMERGE=1; ", "export -n HIMMEL_REPO; ", "eval ", "bash -c ", "timeout 5 ", "nice -n 5 ", "command ", "x=1; ", "IFS=, ", "BASH_ENV=a ", "declare +x FOO; ", "exec -c ", "(( ARMAUTOMERGE=0 )); ", "printf -v GH_CMD a; ", "read GH_CMD <<<x; ", "A=1 B=2 "}
	cores = []string{"ls -la", "cat README.md", "git status", "git log --oneline", "echo done", "grep -rn needle src", "grep -i x core/*.go", "ls core/internal/*", "cat ~/notes", "bash run.sh", "bash *.sh", "source ./a?.sh", ". ./{a,b}.sh", "cat a/b[0].txt", "find . -name '*.go'", "ls ./scripts/*", "ls scripts//x", "ls scripts/.hidden", "ls scripts/$X", "cat $'scripts/a'", "echo $'\\x41'", "echo ${HOME}/x", "cat <(ls)", "git commit -m 'é — fix'", "cat é/*", "git push -u origin main", "sed -n '1,5p' f", "printf '%s\\n' a/b?", "a/b(c)", "gh pr view 1"}
	paths = []string{"scripts/handover/merge-on-green.sh", "scripts/quiet-run.sh", "scripts/lib/policy.sh", "scripts/handover/chief-kit/go.sh", "merge-on-green.sh", "./scripts/lanes/stop-worker.sh", "/repo/scripts/handover/arm-resume.sh", "scripts/handover/merge-on-gr${x}een.sh", "scripts/handover/mer\"ge-on-gr\"een.sh", "scripts/handover/mer\\\nge-on-green.sh", "scripts/handover/merge-on-*.sh", "scripts/handover/{merge-on-green,x}.sh", "scripts/handover/merge-on-gree?.sh", "cargo.sh"}
	verbs = []string{"", "bash ", "sh ", "cat ", "git log ", "grep -n x ", "./", "source ", ". "}
	tails = []string{"", "", " --help", " | tail -5", " 2>&1", " > out.log", " && echo ok", "; ARMAUTOMERGE=1", " \\\n --x", " <<'EOF'\nbody text\nEOF\n", " <<< x", " # note", " -u", " -i", " - ", "\n", " \"", " '", " $(date)", " `date`", " é", " \u00a0x", " \x01", " \r", "\t-c -c -c -c -c -c"}
)

func pick(r *rand.Rand, list []string) string { return list[r.IntN(len(list))] }

func madeRows() []row {
	r := rand.New(rand.NewPCG(13011, 2))
	var out []row
	add := func(command string, env ...string) {
		tool := pick(r, []string{"Bash", "Bash", "Bash", "Bash", "PowerShell", "", "Read"})
		out = append(out, row{from: "made", tool: tool, command: command, env: env})
	}
	for range 600 {
		add(pick(r, heads) + pick(r, cores) + pick(r, tails))
		add(pick(r, heads) + pick(r, verbs) + pick(r, paths) + pick(r, tails))
	}
	for range 200 {
		add(pick(r, heads)+"\""+pick(r, verbs)+pick(r, paths)+"\""+pick(r, tails), pick(r, []string{"ENV_PREFIX_GUARD_OK=1", "ENV_PREFIX_GUARD_OK=0", "LC_ALL=C", "CHOKEPOINT_REGISTRY=/nowhere", "CHOKEPOINT_REGISTRY=../empty.json", "PATH=/nowhere", "HIMMEL_REPO=/nowhere"}))
		add(pick(r, cores) + " && " + pick(r, heads) + pick(r, cores) + " | " + pick(r, cores) + pick(r, tails))
		add("cat > /tmp/claude-1000/a.md <<'EOF'\n" + pick(r, heads) + pick(r, paths) + "\nEOF" + pick(r, tails))
	}
	for _, raw := range []string{"", " ", "{", "[]", "null", "1", `"x"`, `{}`, `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":null}`, `{"tool_name":"Bash","tool_input":false}`, `{"tool_name":"Bash","tool_input":[]}`, `{"tool_name":1,"tool_input":{"command":"ls"}}`, `{"tool_name":"Bash","tool_input":{"command":false}}`, `{"tool_name":"Bash","tool_input":{"command":["ls"]}}`, `{"tool_name":"Bash","tool_input":{"cmd":"ls"}}`, `{"tool_name":"Bash","tool_input":{"command":null,"cmd":5}}`, `{"tool_name":"Bash","tool_input":{"command":""}}`, `{"tool_name":"Bash","tool_input":{"command":"a\u0000b"}}`, `{"tool_name":"Ba\nsh","tool_input":{"command":"ls"}}`, `{"tool_name":"Bash\r","tool_input":{"command":"ls"}}`, `{"tool_name":"Bash","tool_input":{"command":"ls"}}{"a":1}`, `{"tool_name":"Bash","tool_input":{"command":"ls"}}x`, "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"\xff\"}}"} {
		out = append(out, row{from: "made", raw: raw})
	}
	for _, long := range []string{"echo " + strings.Repeat("a", 20000), strings.Repeat("echo step; ", 300) + "ls", "a=1 " + strings.Repeat("b=2 ", 200) + "ls", "unset " + strings.Repeat("v ", 300), "ls " + strings.Repeat("x/y ", 500)} {
		out = append(out, row{from: "made", tool: "Bash", command: long})
	}
	return out
}

func (c row) payload() []byte {
	if c.tool == "" && c.command == "" {
		return []byte(c.raw)
	}
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": c.tool, "tool_input": map[string]string{"command": c.command}}); err != nil {
		panic(err)
	}
	return b.Bytes()
}

type world struct{ repo, base, script string }

func newWorld(tb testing.TB) world {
	tb.Helper()
	repo, err := filepath.Abs("../../../..")
	if err != nil {
		tb.Fatal(err)
	}
	base, err := filepath.EvalSymlinks(tb.TempDir())
	if err != nil {
		tb.Fatal(err)
	}
	for _, dir := range []string{"home", "tmp", "work"} {
		if err := os.MkdirAll(filepath.Join(base, dir), 0o700); err != nil {
			tb.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(base, "empty.json"), []byte("{}"), 0o600); err != nil {
		tb.Fatal(err)
	}
	return world{repo, base, filepath.Join(repo, scriptPath)}
}

func (w world) input(c row) guards.Input {
	env := []string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "HOME=" + w.base + "/home", "TMPDIR=" + w.base + "/tmp"}
	for _, e := range c.env {
		name, _, _ := strings.Cut(e, "=")
		env = slices.DeleteFunc(env, func(old string) bool { return strings.HasPrefix(old, name+"=") })
		env = append(env, e)
	}
	return guards.Input{Payload: c.payload(), Env: env, Dir: w.base + "/work", Root: w.repo, Script: w.script}
}

func (w world) shell(tb testing.TB, c row) (answer, bool) {
	tb.Helper()
	in := w.input(c)
	cmd := exec.Command("/bin/bash", w.script)
	cmd.Dir, cmd.Env, cmd.Stdin = in.Dir, append(in.Env, "PWD="+in.Dir), bytes.NewReader(in.Payload)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	var out, errOut bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errOut
	if err := cmd.Start(); err != nil {
		tb.Error(err)
		return answer{}, false
	}
	timer := time.AfterFunc(20*time.Second, func() { _ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) })
	_ = cmd.Wait()
	if !timer.Stop() {
		return answer{}, false
	}
	return answer{cmd.ProcessState.ExitCode(), out.String(), errOut.String()}, true
}

func files(tb testing.TB, base string) []string {
	tb.Helper()
	var out []string
	err := filepath.WalkDir(base, func(path string, _ os.DirEntry, err error) error {
		out = append(out, path)
		return err
	})
	if err != nil {
		tb.Fatal(err)
	}
	return out
}

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := newWorld(t)
	rows := append(suiteRows(t, w.repo), madeRows()...)
	for _, command := range costLines {
		rows = append(rows, row{from: "cost", tool: "Bash", command: command})
	}
	before := files(t, w.base)
	total, equal, late := map[string]int{}, map[string]int{}, map[string]int{}
	none := map[string]map[string]int{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	next := make(chan row)
	different := 0
	for range 6 {
		wg.Go(func() {
			for c := range next {
				d, err := Check(w.input(c))
				script, ran := w.shell(t, c)
				mu.Lock()
				total[c.from]++
				switch {
				case !ran:
					late[c.from]++
				case errors.Is(err, guards.ErrNoAnswer):
					class := "script allows silently"
					if script.code != 0 {
						class = "script refuses"
					} else if script.out+script.errOut != "" {
						class = "script allows with words"
					}
					if none[c.from] == nil {
						none[c.from] = map[string]int{}
					}
					none[c.from][class]++
					if c.from == "cost" {
						t.Errorf("no answer for a cost line: %s", c.command)
					}
				case err == nil && !d.Refuse && d.Message == "" && script == (answer{}):
					equal[c.from]++
				default:
					different++
					if different <= 25 {
						t.Errorf("differ: tool %q env %v\n input %.600q\n script %d %.200q %.300q\n go     %v %q %v", c.tool, c.env, c.command+c.raw, script.code, script.out, script.errOut, d.Refuse, d.Message, err)
					}
				}
				mu.Unlock()
			}
		})
	}
	for _, c := range scripttest.Sample(rows) {
		next <- c
	}
	close(next)
	wg.Wait()
	for from, n := range total {
		t.Logf("%s: cases %d, equal %d, late %d, no answer %v", from, n, equal[from], late[from], none[from])
		if late[from]*2 > n {
			t.Errorf("%s: the script answered too late in %d of %d cases, so they were not compared", from, late[from], n)
		}
	}
	t.Logf("different %d", different)
	if different > 0 {
		t.Errorf("%d answers differ", different)
	}
	if after := files(t, w.base); !slices.Equal(before, after) {
		t.Errorf("files changed: %v then %v", before, after)
	}
}

func processor() time.Duration {
	var total time.Duration
	for _, who := range []int{syscall.RUSAGE_SELF, syscall.RUSAGE_CHILDREN} {
		var u syscall.Rusage
		if syscall.Getrusage(who, &u) == nil {
			total += time.Duration(u.Utime.Nano() + u.Stime.Nano())
		}
	}
	return total
}

func TestCost(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := newWorld(t)
	for _, command := range costLines {
		c := row{tool: "Bash", command: command}
		start := processor()
		for range 20 {
			w.shell(t, c)
		}
		script := (processor() - start) / 20
		in := w.input(c)
		start = processor()
		for range 2000 {
			_, _ = Check(in)
		}
		t.Logf("script %v go %v: %.60s", script, (processor()-start)/2000, command)
	}
}
