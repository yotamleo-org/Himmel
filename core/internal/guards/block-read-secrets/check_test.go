package readsecrets

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

var costLines = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	`cd docs && for f in a.txt b.txt c.txt; do echo "== $f"; grep -n alpha "$f" 2>/dev/null | head -5; done; ` +
		`printf 'done\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; ` +
		`find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log`,
	`set -o pipefail; n=$(ls scripts | wc -l); if [ "$n" -gt 3 ]; then echo "many: $n"; else echo few; fi; ` +
		`sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s`,
	`git commit -m "feat(demo): [DEMO-1] add the sample file"`, "git push -u origin feat/demo-1-sample",
}

var heads = []string{
	"ls", "ls -la", "cat", "head -n 3", "tail -f", "grep -rn needle", "grep -e", "grep -f", "rg", "sed -n 1p", "awk 1",
	"jq .", "wc -l", "git log --oneline", "git show", "git -c a=b commit -m", "echo", "printf '%s'", "find . -name", "du -sh",
	"file", "diff a", "stat", "cd", "test -s", "date", "sort", "env", "bash -c", "xargs cat", "python -c", "set -x", "gh api",
	"cp", "source", "for f in a; do cat", "FOO=1 cat", "sudo cat", "printenv", "curl -d",
}

var args = []string{
	"", "README.md", "docs", ".", "..", "-", "--", "-n", ".env", ".env.example", "a/.env", "id_rsa", "~/.ssh/id_rsa",
	"x.pem", "x.key", "monkey", "keys.txt", "key-a.env", "adc.json", "credentials.json", "secrets.yaml", ".netrc",
	"hosts.yml", "config", ".aws/x", "tokenizer.go", "environment.md", "link", "keylink", "secretdir/x", "dangling",
	"loop", "plainlink", "certlink", "certfolder", "certs.pem/", "s/a/x.key/", "hidden", "-f.env", "-fx.pem", "--file=.env", "--file=link", "-flink", "a=link", "a:link",
	"a@link", "a!link", "'link'", `"a link"`, "l'i'nk", "'.en'v", `".e'n'v"`, "'a;cat .env'", "'a|b'", "'x -f link'",
	"'$HOME'", `"$X"`, `a\ b`, "*", "'*'", "'a *'", "a?", "[x]", "'[x] y'", "{a,b}", "<", "<.env", "(x)", "'(x) y'",
	"'[DEMO-1] y'", "#x", "-exec", "-ok", "sh", "/bin/bash", "bash.exe", "xtrace", "x_trace", "XTRACE", "-o", "-c",
	"-e", "-f", "--regexp", "é", "a\tb", "a\rb", "~", "~/link", "../work/link", "HEAD:.env", "@hidden", "!!", "a b",
	"-x", "set", "printenv", "declare", "GREP_OPTIONS", "system", "getline", "ssh", "python3", "awk", "/etc/shadow",
}

var tails = []string{
	"", " | head -5", " | sort | uniq -c", " > out.log", " >> out.log", " 2>/dev/null", " > out.log 2>&1", " > .env",
	" > link", " && echo ok || echo empty", "; cat README.md", "\ncat link", "; cat .env", " &", " |", " ;", " ;;",
	" & ls", " |& cat", " < x", " \\\n -l", " # c", " 2>", " >", "\n", "\n\n", " && ", "; ;",
}

var wholes = []string{
	`awk 'BEGIN{system("set -x")}'`, `awk 'BEGIN{"set -x" | getline v}'`, `awk 'BEGIN{print | "set -x"}'`,
	`awk 'BEGIN{system("declare -p")}'`, `echo y | xargs awk 'BEGIN{system("set -x")}'`,
	"", " ", "\n", ";", "|", ">x", "2>&1", "ls >x y", "> x ls", "'ls'", `"cat" x`, "/bin/cat x", "c\\at x", "ls;ls",
	"echo 'a\nb'", "echo \"a", "echo 'a", "echo a2>x", "echo 2 >x", "ls 'a' 'b'", "echo ''", `echo ""`,
	"ls " + strings.Repeat("a", 250), "ls " + strings.Repeat("a ", 800), "ls " + strings.Repeat("a ", 5000),
}

var reads = []string{
	"", "README.md", "/x/README.md", ".env", "/x/.env.example", "link", "hidden", "dangling", "~/.ssh/id_rsa", "a b",
	"*", "é", "secretdir/x", "docs/", ".", "/proc/1/environ", "/x/y.pem", "plainlink", "certlink", "certs.pem/", "'.env'",
}

// shaped are the forms of the long lines; X is replaced by each of args.
var shaped = []string{
	"cd docs && cat X", "cd X && ls", `for f in a.txt X; do cat "$f"; done`, `for f in a.txt b.txt; do X "$f"; done`,
	`for f in a b; do grep -n X "$f" 2>/dev/null | head -5; done; wc -l X`, `n=$(cat X | wc -l); echo "$n"`,
	`n=$(ls X); if [ "$n" -gt 3 ]; then echo "many: $n"; else echo few; fi`, `echo X$f`, `echo "X$n" | xargs echo`,
	"set -o pipefail; cat X | tr a-z A-Z | cut -c1-6 && du -sh X 2>/dev/null; date +%s", "set X", "set -o X",
	"echo y | xargs X", "echo $(ls) X", "n=$(X) ls", "find . -name '*.md' -newer X | sort | uniq -c",
	"find . -name 'X' | awk '{print $1}'", "printf 'X\\n' > out.log 2>&1; test -s out.log && echo ok || echo empty",
	"cd docs && cat { X", "cd docs && { cat X; }", "cd docs && ls > { X", "cd docs && { X", "cd docs &&\n{\ncat X\n}",
	"cat '.e\\X'", "cat .e$x\"X\"", "{ cat X; }", "for f in X; do { ls; }; done", "if ls; then X; fi",
	"cat $(ls) X", "X $(ls)", "$(ls) X", "echo $(ls)#; X", "set -o pipefail $(ls) X", "git log $(ls) X",
	"echo $(echo $(ls) X)", "awk 'BEGIN{system(\"X\")}'", "awk 'BEGIN{\"X\" | getline v; print v}'",
	"ls | awk '{print | \"X\"}'", "echo y | xargs awk 'BEGIN{system(\"X\")}'", "grep X GREP_OPTIONS",
	"echo \"x\" | awk -e 'BEGIN{system(\"X\")}'",
}

// started are the forms in which another program starts X.
var started = []string{
	"find . -name x -exec X \\;", "find . -execdir X {} +", "find . -ok X ';'", "git -c alias.x='!X' x", "git -c alias.x='X' x",
	"git -c core.pager='X' log", "git -c core.sshCommand='X' fetch", "git -c core.fsmonitor='X' status",
	"git -c sequence.editor='X' rebase", "git -c diff.external='X' diff", "git -c pager.log='X' log", "git rebase -x 'X' main",
	"git rebase --exec='X' main", "git bisect run X", "git submodule foreach 'X'", "git submodule foreach X",
	"git fetch --upload-pack 'X' origin", "git clone --upload-pack='X' a b", "git push --receive-pack 'X' origin",
	"git archive --exec='X' main", "cd docs && git bisect run X", "ls | git bisect run X", "fd x -x X", "fd -HIx X",
	"fd x --exec-batch=X", "parallel X ::: a", "watch -n 5 X", "flock f X", "flock -w 5 f -c 'X'", "taskset -c 0 X",
	"systemd-run --user -p A=b X", "script -qc 'X' /dev/null", "su -c 'X' user", "ssh -o ProxyCommand='X' host",
	"rsync -a -e 'X' a b:c", "tar -xf a.tar --to-command='X'", "tar -cf a.tar --checkpoint-action=exec='X' d",
}

// startable are harmless and secret commands for X.
var startable = []string{"cat .env", "cat README.md", "ls", "cat link", "printenv", "git log", "head -n 3 keylink"}

// swaps replace one word at a time of the two long cost lines.
var swaps = []string{
	".env", "printenv", "env", "set", "-x", "xargs", "$f", "$n", "$HOME", "'*'", "*", "link", "keylink", "{", "}", "(",
	")", "&", "<", "|", ";", "`ls`", "$(printenv)", "bash", "declare", "-exec", "-o", "x_trace", "a=b", "\\", "#", "''",
}

func long() []string {
	var out []string
	for _, line := range costLines[4:6] {
		words := strings.Split(line, " ")
		for i := range words {
			for j := range 4 {
				changed := slices.Clone(words)
				changed[i] = swaps[(i*4+j)%len(swaps)]
				out = append(out, strings.Join(changed, " "))
			}
			for _, s := range []string{".env", "{"} {
				out = append(out, strings.Join(slices.Insert(slices.Clone(words), i, s), " "))
			}
		}
	}
	return out
}

var edits = []string{
	`sed -f -i .env`, `awk -F -i inplace '{print}' .env`, `sed p "--" -i .env`, `awk "-i" inplace '{print}' .env`,
	`sed -e 'p -i x' .env`, `jq '.env'$Y`, `jq '.env'$y`, `jq 'link'$y`, `jq 'link'$(ls)`, `jq 'link'$1`, `jq "link$(ls)" x`,
	"jq 'link'`ls`", `jq 'keylink'$(ls)`, `jq 'hidden'$(echo)`, `jq -r 'link'$(ls) docs/a.txt`, `jq '.a[$y]' README.md`,
	`sed p .env # -i`, `sed --debug -i s/a/b/ .env`, `awk -i inplace -v inplace::enable=0 1 .env`, `sed -i s/a/b/ .env`,
	`sed -i 's/--dry-run//g' .env`, `sed -i 'w /dev/stdout' link`, `sed -i s/a/b/ link`, `sed 's/a/b/' -i link`,
	`awk -i inplace 'END{print}' link`, `awk -i inplace '{print > "/dev/stderr"}' .env`, `sed -i '$a KEY=1' .env`,
	`awk -i inplace -E prog.awk .env`, `awk -i inplace -sf prog.awk .env`, `awk -i inplace -i lib 1 link`, `awk -i inplace -F : 1 link`,
	`sed -i 's/a/b/' README.md`, `awk -i inplace 1 README.md`, `sed -i '$a KEY=1' README.md`,
}

type world struct {
	root, repo, home, work string
	env                    []string
}

func build(t testing.TB) world {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	repo, err := filepath.Abs("../../../..")
	if err != nil {
		t.Fatal(err)
	}
	w := world{root: root, repo: repo, home: root + "/home", work: root + "/work"}
	for _, d := range []string{"home/.ssh", "home/.himmel/secrets", "work/docs", "work/certs.pem", "tmp"} {
		if err := os.MkdirAll(filepath.Join(root, d), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for _, f := range []string{"work/README.md", "work/.env", "work/made.key", "work/docs/a.txt", "home/.ssh/id_rsa", "home/.himmel/secrets/x"} {
		if err := os.WriteFile(filepath.Join(root, f), []byte("x\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for link, to := range map[string]string{
		"work/link": w.home + "/.ssh/id_rsa", "work/keylink": ".env", "work/hidden": w.home + "/.himmel/secrets/x",
		"work/secretdir": w.home + "/.himmel/secrets", "work/dangling": "nowhere/x", "work/loop": "loop",
		"work/plainlink": "README.md", "work/certlink": "made.key", "work/certfolder": "certs.pem", "work/a link": w.home + "/.himmel/secrets/x", "home/link": "secrets",
	} {
		if err := os.Symlink(to, filepath.Join(root, link)); err != nil {
			t.Fatal(err)
		}
	}
	return w
}

func (w world) input(payload string) guards.Input {
	return guards.Input{
		Payload: []byte(payload), Dir: w.work, Root: w.repo,
		Env: append([]string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "HOME=" + w.home, "TMPDIR=" + w.root + "/tmp", "PWD=" + w.work}, w.env...),
	}
}

func (w world) script(t testing.TB, payload string) (code int, out, said string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/bash", w.repo+"/"+scriptPath)
	in := w.input(payload)
	var stdout, stderr bytes.Buffer
	cmd.Dir, cmd.Env, cmd.Stdin, cmd.Stdout, cmd.Stderr = in.Dir, in.Env, strings.NewReader(payload), &stdout, &stderr
	err := cmd.Run()
	var exit *exec.ExitError
	if ctx.Err() != nil || err != nil && !errors.As(err, &exit) {
		t.Errorf("the script did not run: %v %v on %q", err, ctx.Err(), payload)
	}
	return cmd.ProcessState.ExitCode(), stdout.String(), stderr.String()
}

func encode(tool string, input map[string]string) string {
	b, err := json.Marshal(map[string]any{"tool_name": tool, "tool_input": input})
	if err != nil {
		panic(err)
	}
	return string(b)
}

func bash(command string) string { return encode("Bash", map[string]string{"command": command}) }

var suiteCall = regexp.MustCompile(`j_(bash|read|grep) '([^']*)'`)

// A file is judged where the system opens it, by the script and by Go.
func TestFileBehindAFolderLink(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := build(t)
	for _, d := range []string{"home/.himmel/secrets/deep", "work/docs/deep"} {
		if err := os.Mkdir(filepath.Join(w.root, d), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for link, to := range map[string]string{
		"side": w.home + "/.himmel/secrets/deep", "entry.md": "side/../x", "plain": "docs/deep", "plain.md": "plain/../a.txt",
	} {
		if err := os.Symlink(to, filepath.Join(w.work, link)); err != nil {
			t.Fatal(err)
		}
	}
	for command, want := range map[string]int{
		"cat entry.md": 2, "cat side/../x": 2, "cat side/..": 2, "cat plain.md": 0, "cat plain/../a.txt": 0,
	} {
		code, _, _ := w.script(t, bash(command))
		if code != want {
			t.Errorf("%s: the script ended with %d, want %d", command, code, want)
		}
		if _, err := Check(w.input(bash(command))); err == nil && want != 0 {
			t.Errorf("%s: answered as allowed in Go", command)
		}
	}
}

func payloads(t *testing.T, w world) map[string][]string {
	t.Helper()
	out := map[string][]string{}
	add := func(from, p string) { out[from] = append(out[from], p) }
	for _, c := range costLines {
		add("cost", bash(c))
	}
	suite, err := os.ReadFile(w.repo + "/scripts/hooks/test-block-read-secrets.sh")
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range suiteCall.FindAllStringSubmatch(string(suite), -1) {
		tool, key := map[string]string{"bash": "Bash", "read": "Read", "grep": "Grep"}[m[1]],
			map[string]string{"bash": "command", "read": "file_path", "grep": "path"}[m[1]]
		add("own suite", encode(tool, map[string]string{key: m[2]}))
	}
	others, err := filepath.Glob("../*/testdata/cases.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range others {
		for _, c := range scripttest.Load(t, f) {
			add("other checks", strings.ReplaceAll(c.Payload(), scripttest.RootMark, w.root))
		}
	}
	recorded, err := os.ReadFile("../block-write-into-main-checkout/testdata/recorded.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for line := range strings.Lines(string(recorded)) {
		var c struct{ In string }
		if err := json.Unmarshal([]byte(line), &c); err != nil || c.In == "" {
			t.Fatal("a recorded case cannot be read", err)
		}
		add("recorded calls", strings.ReplaceAll(c.In, "{ROOT}", w.root))
	}
	for i, h := range heads {
		for j, a := range args {
			add("made up", bash(h+" "+a+tails[(i+j)%len(tails)]))
		}
	}
	for i, tail := range tails {
		for j := range heads {
			add("made up", bash(heads[j]+" "+args[(i*7+j)%len(args)]+tail))
		}
	}
	for _, c := range wholes {
		add("made up", bash(c))
	}
	for _, c := range edits {
		add("edits", bash(c))
	}
	for i, s := range shaped {
		for j, a := range args {
			if (i+j)%2 == 0 || i < 3 {
				add("long forms", bash(strings.ReplaceAll(s, "X", a)))
			}
		}
	}
	for _, form := range started {
		for _, c := range startable {
			add("started", bash(strings.ReplaceAll(form, "X", c)))
		}
	}
	for _, c := range long() {
		add("changed long lines", bash(c))
	}
	for _, f := range reads {
		add("made up", encode("Read", map[string]string{"file_path": f}))
		add("made up", encode("Grep", map[string]string{"path": f, "pattern": "x"}))
		add("made up", encode("Edit", map[string]string{"file_path": f}))
	}
	for _, p := range []string{
		"", " ", "{}", "[]", "null", "{", "x", `{"tool_name":"Bash"}`, `{"tool_name":"Bash","tool_input":null}`,
		`{"tool_name":"Bash","tool_input":{"command":1}}`, `{"tool_name":1}`, `{"tool_input":"x"}`,
		bash("ls") + bash("cat .env"), bash("ls") + "x", bash("ls\x00x"), bash("ls\x01x"),
		`{"tool_name":"Read","tool_input":{"file_path":"a\u0001b"}}`, "\ufeff" + bash("ls"),
		`{"tool_name":"Bash","tool_input":{"command":"ls","command":"cat .env"}}`,
	} {
		add("made up", p)
	}
	return out
}

func TestNoAnswerForSpecialBlanks(t *testing.T) {
	w := build(t)
	if _, err := Check(w.input(bash("cat README.md"))); err != nil {
		t.Errorf("an ordinary space: err = %v, want an answer", err)
	}
	for _, r := range []rune{'\v', '\f', 0x85, 0xa0, 0x1680, 0x2003, 0x2007, 0x2028, 0x202f, 0x205f, 0x3000} {
		if _, err := Check(w.input(bash("cat README.md" + string(r) + "x"))); !errors.Is(err, guards.ErrNoAnswer) {
			t.Errorf("U+%04X: err = %v, want no answer", r, err)
		}
	}
}

// TestSameAnswerAsScript compares every answer that Go gives. A call without one
// has none to compare: its answer is the script's, which the program then runs.
// TestBothRunnersWithTheLivePorts in the cli package compares such calls.
func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := build(t)
	all := payloads(t, w)
	for from, cases := range all {
		var (
			mu                  sync.Mutex
			equal, none, differ int
			wg                  sync.WaitGroup
		)
		next := make(chan string)
		for range runtime.NumCPU() {
			wg.Go(func() {
				for p := range next {
					d, err := Check(w.input(p))
					if errors.Is(err, guards.ErrNoAnswer) {
						mu.Lock()
						none++
						mu.Unlock()
						continue
					}
					code, out, said := w.script(t, p)
					mu.Lock()
					if err == nil && !d.Refuse && d.Message == "" && code == 0 && out == "" && said == "" {
						equal++
					} else {
						differ++
						if differ <= 20 {
							t.Errorf("%s: answers differ on %q\n script %d %q %q\n go %+v %v", from, p, code, out, said, d, err)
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
		t.Logf("cases compared, %s: %d, equal %d, no answer in Go %d, different %d", from, len(cases), equal, none, differ)
		if differ > 0 {
			t.Errorf("%s: %d different", from, differ)
		}
	}
	for i, c := range costLines {
		_, err := Check(w.input(bash(c)))
		t.Logf("cases compared, cost line %d answered in Go: %v", i+1, err == nil)
	}
	for _, c := range costLines {
		if _, err := Check(w.input(bash(c))); err != nil {
			t.Errorf("%s: %v", c, err)
		}
	}
	var made []string
	err := filepath.WalkDir(w.root, func(p string, e fs.DirEntry, err error) error {
		if err == nil && !e.IsDir() {
			made = append(made, p)
		}
		return err
	})
	if err != nil || len(made) != 17 {
		t.Errorf("files in the made-up tree after the runs: %d, %v, %v", len(made), made, err)
	}
}
