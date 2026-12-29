package autoapprove

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

type testCase struct {
	name    string
	payload string
	env     []string
}

func call(command string, extra map[string]any) string {
	doc := map[string]any{"tool_name": "Bash", "tool_input": map[string]any{"command": command}}
	for k, v := range extra {
		doc[k] = v
	}
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(doc); err != nil {
		panic(err)
	}
	return strings.TrimSuffix(b.String(), "\n")
}

var costLines = []string{
	"ls -la docs", "cat README.md", "git log --oneline -5", "git status --short",
	"cd docs && for f in a.txt b.txt c.txt; do echo \"== $f\"; grep -n alpha \"$f\" 2>/dev/null | head -5; done; printf 'done\\n' > out.log 2>&1; test -s out.log && echo ok || echo empty; find . -name '*.md' -newer out.log | sort | uniq -c | awk '{print $1}' | xargs echo; wc -l out.log",
	"set -o pipefail; n=$(ls scripts | wc -l); if [ \"$n\" -gt 3 ]; then echo \"many: $n\"; else echo few; fi; sed -n '1,20p' README.md | tr a-z A-Z | cut -c1-60 && du -sh docs 2>/dev/null; date +%s",
	"git commit -m \"feat(demo): add the sample file\"", "git push -u origin feat/sample",
}

var seeds = strings.Split(`ls
ls -la
ls -R
ls -R /
ls -R docs
ls --recursive /
ls --color=auto docs
ls --bogus
cat README.md
cat $f
cat < input
head -n 5 a
tail -f log
grep foo bar
grep -r foo .
grep -r foo /
grep -r foo
grep -rn -e foo docs
grep -e foo -r /
grep -d recurse x /
grep -dskip x /
grep -d bogus x y
grep -m 3 -r x docs
grep -m x y z
grep --directories recurse x /
grep --regexp=foo -r docs
grep --include=*.go -r x docs
grep -R x ~
grep -R x ~/docs
grep -R x $HOME
grep -R x ${HOME}/a
grep -R x docs*
grep -R x ..
grep -R x ../..
grep -r x 2>/dev/null
grep -r x /usr 2>&1
grep "a|b" f
grep 'a;b' f
egrep -r x docs
fgrep -f pats -r docs
rg foo
rg foo /
rg foo docs
rg --files
rg --files /
rg -z x
rg -ez x
rg --pre cmd x
rg --pre-glob x y
rg --search-zip x
rg -g '*.go' x src
rg --type go x src
rg --bogus x src
ripgrep x /
ag foo
ag foo /
ag --pager less x
ag -g x /
ag --depth 2 x src
du -sh docs
du -sh /
du -sh
du --max-depth=1 .
du --files0-from=x
du --files0 x
wc -l a
wc --files0-from x
wc --fi x
sort a
sort -o out a
sort -ro out a
sort --output=out a
sort --out out a
sort --compress-program=sh a
sort -T /x a
sort -k 2 a
sort -t , a
sort -- -o a
sort -k -- -o a
sort a 2>/dev/null
sort a 2> -o
sort < a
sort <<E
sort a*
sort -S 1M a
tree
tree docs
tree /
tree -L 2 docs
tree -o out
tree --output=out
tree --noreport docs
tree --bogus
xxd a
xxd a b
xxd -r a
xxd -s 4 a
xxd a > /dev/null
uniq a
uniq a b
uniq -c a
uniq -f 1 a
uniq --skip-fields 1 a
uniq -- a b
uniq - out
base64 a
base64 -o out a
base64 --output=out
base64 -d a
file a
file -C -m x
file --compile x
find . -name '*.go'
find . -name x -maxdepth 2
find /
find / -maxdepth 1
find / -maxdepth x
find // -name a
find /. -name a
find /./ -name a
find /c -name a
find /c/ -name a
find 'C:\' -name a
find C:/ -name a
find %USERPROFILE% -name a
find ~ -name a
find ~/ -name a
find "~" -name a
find ~/docs -name a
find $HOME -name a
find "$HOME" -name a
find '$HOME' -name a
find ${HOME}/ -name a
find $USERPROFILE -name a
find "${USERPROFILE}\\" -name a
find $HOMEX -name a
find {/,x} -name a
find {a,b} -name a
find {//,x}
find /a/.. -name a
find -H / -name a
find -D stat / -name a
find -O3 / -name a
find -- / -name a
find . -exec rm {} ;
find / -exec echo -maxdepth 1 ;
find . -execdir ls \;
find . -delete
find . -fprint out
find . -fls out
find . *
find . -name x -ok rm ;
/usr/bin/find / -name a
find.exe / -name a
"find" / -name a
f"in"d / -name a
find . -newer a
find . ../x
cd sub
cd sub && ls
cd sub && find . -name a
cd sub && find -name a
cd / && find . -name a
cd / && ls -R
cd / && grep -r x
cd rootlink && find . -name a
cd rootlink && grep -r x .
cd sub && cd .. && ls -R
cd ~ && ls -R
cd ~root && ls -R
cd "~" && ls -R
cd $X && find . -name a
cd -P sub && ls -R
cd nowhere && ls -R
cd . && ls -R
cd .. && ls -R
cd ../x && find . -name a
cd sub; ls -R
ls; cd sub && ls -R
if true; then cd sub; fi; ls -R
pushd sub && ls -R
popd && ls -R
cd sub && ls -R /usr
echo cd && ls -R
git status
git status --short
git log --oneline -5
git diff
git diff --stat HEAD~1
git show HEAD
git -C sub status
git --git-dir=.git log
git --git-dir .git log
git --no-pager log
git -c core.pager=sh log
git --exec-path=x status
git --bogus status
git "-c" a=b log
git '--no-pager' log
git log --output=out
git log --out=out
git diff --ext-diff
git diff --textconv
git show --text HEAD
git cat-file --filters HEAD:a
git grep -O x
git grep -Ovim x
git grep --open-files-in-pager x
git grep x
git symbolic-ref HEAD
git symbolic-ref HEAD refs/heads/x
git symbolic-ref -d HEAD
git symbolic-ref --del HEAD
git symbolic-ref *
git add a
git commit -m x
git push
git push -f
git push --force-with-lease
git push --force-with-lease origin feat/x
git push --force-with-lease origin main
git push --force-with-lease origin HEAD:main
git push --force-with-lease --force
git push -f --force-with-lease
git push origin --force-with-lease=a:b master
git log *
git l*
git -C * status
git *
/usr/bin/git status
/usr/bin/git push --force-with-lease
"git" status
g\it status
git 'log'
git log -- 'a b'
git rev-parse --abbrev-ref HEAD
git worktree list
git
git -C
git -C x
gh pr view 1
gh pr list
gh pr diff 2
gh pr checks
gh pr merge 1
gh pr view 1 --web
gh pr view 1 -w
gh pr view 1 --we
gh issue view 3
gh repo view
gh release list
gh run view 4
gh workflow list
gh label list
gh auth status
gh auth token
gh -R a/b pr view
gh pr -R a/b view
gh pr "view"
gh api repos
gh
node scripts/jira/dist/index.js get X-1
node /a/scripts/jira/dist/index.js list
node --no-warnings scripts/jira/dist/index.js get
node --require x scripts/jira/dist/index.js
node -e 1
node other.js
node
JIRA_PROJECT_KEY=AB node scripts/jira/dist/index.js get
JIRA_PROJECT_KEY=ab node scripts/jira/dist/index.js get
JIRA_PROJECT_KEY=AB ls
LANG=C ls
LC_ALL=C sort a
TZ=UTC date
FOO=1 ls
PATH=/x ls
$cmd a
"$BIN" a
rm -rf x
curl x
awk '{print}' a
sed -n 1p a
xargs echo
env
printenv HOME
which ls
type ls
test -f a
[ -f a ]
true
: > a
echo hi
printf '%s\n' x
date
seq 3
read x
diff a b
cmp a b
sha256sum a
jq . a
jq -r .x a.json
for f in a b; do cat $f; done
while read x; do echo $x; done < a
if [ -f a ]; then cat a; fi
case x in y) ls;; esac
select x in a; do ls; done
(ls)
( ls )
{ ls; }
! ls
ls && rm a
ls || rm a
ls | rm a
ls & rm a
ls; rm a
ls |& cat
ls 2>&1 | cat
ls &>/dev/null
ls &>>/dev/null
ls >/dev/null 2>&1
ls >> /dev/null
ls 1>/dev/null
ls > /dev/nullx
ls > out
ls >&2
ls >&-
ls \&& rm a
ls \& rm a
ls 2\>& rm a
ls $(rm a)
ls <(rm a)
ls >(rm a)
ls $((1+2))
ls ${x}
ls ${(e)x}
ls $=x
ls $'a'
ls $"a"
ls "a$'"
awk 'BEGIN{system("x")}'
grep 'system(' a
grep 'exec(' a
grep '(' a
grep \( a
echo {a,b}
echo {1..3}
echo '{a,b}'
echo a{b}c
echo "x {a,b}"
ls #comment ; rm a
ls # it's
echo a#b
ls "unterminated
ls 'unterminated
ls \
echo a\\
ca\
t a
"ca"t a
'ls' -R /
l\s
< a cat
2> /dev/null ls
>/dev/null ls
<< E cat
<<< x cat
bash scripts/handover/queue-lock.sh status /a/b.md
HANDOVER_DIR=/a bash scripts/handover/queue-lock.sh acquire /a/b.md
bash "scripts/handover/queue-lock.sh" status /a.md
bash x.sh
bash scripts/cr/impacted-suites.sh 0000000000000000000000000000000000000000..1111111111111111111111111111111111111111
bash scripts/quiet-run.sh shell-unit -- bash scripts/ci/run-shell-tests.sh
/usr/bin/bun /x/scripts/peer-bridge/jobs.ts list
sh -c ls
python3 -c 1`, "\n")

var wrappers = []func(string) string{
	func(c string) string { return c },
	func(c string) string { return "  \t" + c + "\n\n" },
	func(c string) string { return "cd sub && " + c },
	func(c string) string { return "cd / && " + c },
	func(c string) string { return c + " | head -5" },
	func(c string) string { return c + " ; ls" },
	func(c string) string { return "ls\n" + c },
	func(c string) string { return c + " > /dev/null 2>&1" },
	func(c string) string { return c + " > out" },
	func(c string) string { return "\"" + c + "\"" },
	func(c string) string { return "echo '" + c + "'" },
	func(c string) string { return "echo \"" + c + "\"" },
	func(c string) string { return "echo $(" + c + ")" },
	func(c string) string { return "X=1 " + c },
	func(c string) string { return "LANG=C " + c },
	func(c string) string { return "if " + c + "; then echo y; fi" },
	func(c string) string { return "for f in a b; do " + c + "; done" },
	func(c string) string { return "# " + c },
	func(c string) string { return c + " # tail '" },
	func(c string) string { return "cat <<'EOF'\n" + c + "\nEOF" },
	func(c string) string { return strings.ReplaceAll(c, " ", " \\\n ") },
	func(c string) string { return c[:len(c)/2] + "\\\n" + c[len(c)/2:] },
	func(c string) string { return "( " + c + " )" },
	func(c string) string { return c + " &" },
}

var odd = []string{" ", "\t", "\n", "'", "\"", "\\", "\\\n", "#", ";", "|", "&", ">", "<", "(", ")", "{", "}", "$", "`", "*", "?", "[", "~", "/", "..", ",", "=", "-", "--", "$HOME", "${x}", "é", "\r", "\f", "\v", "\x01", "\x7f", "\u2028", "\u00a0", ">/dev/null", "2>&1", " -maxdepth 1", " -r", " /"}

func generated() []testCase {
	var out []testCase
	add := func(name, payload string, env ...string) {
		out = append(out, testCase{name, payload, env})
	}
	for i, s := range seeds {
		for j, w := range wrappers {
			add(fmt.Sprintf("seed-%d-%d", i, j), call(w(s), nil))
		}
	}
	random := rand.New(rand.NewPCG(1, 2))
	for i := range 4000 {
		text := seeds[random.IntN(len(seeds))]
		if random.IntN(3) == 0 {
			text += []string{" && ", " | ", "; ", "\n"}[random.IntN(4)] + seeds[random.IntN(len(seeds))]
		}
		for range 1 + random.IntN(3) {
			at := random.IntN(len(text) + 1)
			text = text[:at] + odd[random.IntN(len(odd))] + text[min(len(text), at+random.IntN(2)):]
		}
		add(fmt.Sprintf("random-%d", i), call(text, nil))
	}
	for i, p := range []string{
		"", " ", "\n", "{", "}", "[]", "null", "1", `"ls"`, `{}`, `{"tool_name":"Bash"}`, `{"tool_input":{"command":"ls"}}`,
		`{"tool_name":"Bash","tool_input":null}`, `{"tool_name":"Bash","tool_input":"ls"}`, `{"tool_name":"Bash","tool_input":{}}`,
		`{"tool_name":"Bash","tool_input":{"command":null}}`, `{"tool_name":"Bash","tool_input":{"command":false}}`,
		`{"tool_name":"Bash","tool_input":{"command":7}}`, `{"tool_name":"Bash","tool_input":{"command":["ls"]}}`,
		`{"tool_name":7,"tool_input":{"command":"ls"}}`, `{"tool_name":"Read","tool_input":{"command":"ls"}}`,
		`{"tool_name":"PowerShell","tool_input":{"command":"ls"}}`, `{"tool_name":"Bash\n","tool_input":{"command":"ls"}}`,
		`{"tool_name":"Bash","tool_input":{"command":""}}`, `{"tool_name":"Bash","tool_input":{"command":"\n\n"}}`,
		call("ls", nil) + call("ls", nil), call("ls", nil) + "x", "\ufeff" + call("ls", nil), call("ls", nil) + "\x00{", `{"tool_name":"Bash","tool_input":{"command":"ls\u0000 /"}}`,
		`{"tool_name":"Bash","tool_input":{"command":"ls \ud800"}}`, `{"tool_name":"Bash","tool_input":{"command":"ls"},"tool_name":"Read"}`,
	} {
		add(fmt.Sprintf("payload-%d", i), p)
	}
	for i, cwd := range []any{"", "relative", "/", "//", "/a/..", "/nonexistent", "@W@", "@W@/sub", "@W@/rootlink", "@W@\n", 7, true, nil, []any{"/"}} {
		for j, c := range []string{"ls", "ls -R", "find . -name a", "grep -r x", "cd sub && ls -R", "cd nowhere && find . -name a"} {
			add(fmt.Sprintf("cwd-%d-%d", i, j), call(c, map[string]any{"cwd": cwd}))
		}
	}
	for i, env := range [][]string{
		{"FIND_ROOTWALK_OK=1"}, {"FIND_ROOTWALK_OK=yes"}, {"FIND_ROOTWALK_OK=0"}, {"HOME="}, {"HOME=/"}, {"HOME=@W@/sub"}, {"HOME=@W@/rootlink"},
		{"HOME=/a b"}, {"CDPATH=/"}, {"LC_ALL=C"}, {"LC_ALL=en_US.UTF-8"}, {"LANG=C"},
	} {
		for j, c := range []string{"ls", "find / -name a", "find $HOME -name a", "cd ~ && find . -name a", "cd sub && ls -R", "cd ~/sub && ls -R"} {
			add(fmt.Sprintf("env-%d-%d", i, j), call(c, nil), env...)
		}
	}
	for i, c := range []string{
		"ls " + strings.Repeat("a", 8000), "ls " + strings.Repeat("a", 9000), strings.Repeat("echo x; ", 900) + "ls",
		strings.Repeat("ls | ", 700) + "rm a", "echo " + strings.Repeat("'a' ", 1500), "echo " + strings.Repeat("\\", 1000),
	} {
		add(fmt.Sprintf("long-%d", i), call(c, nil))
	}
	for i, c := range costLines {
		add(fmt.Sprintf("cost-%d", i), call(c, nil))
	}
	return out
}

func borrowed(t *testing.T) []testCase {
	var out []testCase
	files, err := filepath.Glob("../*/testdata/cases.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range files {
		for i, c := range scripttest.Load(t, f) {
			out = append(out, testCase{name: fmt.Sprintf("%s-%d", filepath.Base(filepath.Dir(filepath.Dir(f))), i), payload: c.Payload()})
		}
	}
	if dir := os.Getenv("P3_CAPTURE"); dir != "" {
		entries, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, e := range entries {
			raw, err := os.ReadFile(filepath.Join(dir, e.Name()))
			if err != nil {
				t.Fatal(err)
			}
			out = append(out, testCase{name: "suite-" + e.Name(), payload: string(raw)})
		}
		t.Logf("%d calls recorded from the suites", len(entries))
	}
	return distinct(out)
}

func distinct(cases []testCase) []testCase {
	seen := map[string]bool{}
	return slices.DeleteFunc(cases, func(c testCase) bool {
		var doc struct {
			Tool  string `json:"tool_name"`
			Input struct {
				Command string `json:"command"`
			} `json:"tool_input"`
		}
		key := c.payload
		if json.Unmarshal([]byte(c.payload), &doc) == nil && doc.Input.Command != "" {
			key = doc.Tool + "\x00" + doc.Input.Command
		}
		old := seen[key]
		seen[key] = true
		return old
	})
}

type world struct{ root, work, script string }

func newWorld(tb testing.TB) world {
	tb.Helper()
	root, err := filepath.EvalSymlinks(tb.TempDir())
	if err != nil {
		tb.Fatal(err)
	}
	script, err := filepath.Abs("../../../../scripts/hooks/auto-approve-safe-bash.sh")
	if err != nil {
		tb.Fatal(err)
	}
	for _, d := range []string{"home/sub", "tmp", "work/sub", "work/docs"} {
		if err := os.MkdirAll(filepath.Join(root, d), 0o700); err != nil {
			tb.Fatal(err)
		}
	}
	if err := os.Symlink("/", filepath.Join(root, "work/rootlink")); err != nil {
		tb.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "work/a"), []byte("a\n"), 0o600); err != nil {
		tb.Fatal(err)
	}
	return world{root, filepath.Join(root, "work"), script}
}

func (w world) input(c testCase) guards.Input {
	env := []string{"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "HOME=" + w.root + "/home", "TMPDIR=" + w.root + "/tmp", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1", "GIT_CEILING_DIRECTORIES=" + w.root}
	for _, e := range c.env {
		key, _, _ := strings.Cut(e, "=")
		env = slices.DeleteFunc(env, func(old string) bool { return strings.HasPrefix(old, key+"=") })
		env = append(env, strings.ReplaceAll(e, "@W@", w.work))
	}
	return guards.Input{Payload: []byte(strings.ReplaceAll(c.payload, "@W@", w.work)), Env: env, Dir: w.work, Script: w.script}
}

type result struct {
	code           int
	stdout, stderr string
	cpu            time.Duration
}

func (w world) shell(tb testing.TB, c testCase) result {
	tb.Helper()
	in := w.input(c)
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", w.script)
	cmd.Dir, cmd.Env, cmd.Stdin = w.work, append(in.Env, "PWD="+w.work), bytes.NewReader(in.Payload)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	var exit *exec.ExitError
	if ctx.Err() != nil {
		tb.Logf("%s: the script did not finish", c.name)
		return result{code: -1}
	}
	if err != nil && !errors.As(err, &exit) {
		tb.Errorf("%s: the script did not finish: %v", c.name, err)
		return result{code: -1}
	}
	return result{cmd.ProcessState.ExitCode(), stdout.String(), stderr.String(), cmd.ProcessState.UserTime() + cmd.ProcessState.SystemTime()}
}

func (w world) listing(tb testing.TB) string {
	tb.Helper()
	var b strings.Builder
	err := filepath.WalkDir(w.root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		fmt.Fprintln(&b, path, info.Mode(), info.Size())
		return nil
	})
	if err != nil {
		tb.Fatal(err)
	}
	return b.String()
}

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := newWorld(t)
	cases := scripttest.Sample(append(generated(), borrowed(t)...))
	before := w.listing(t)
	var mu sync.Mutex
	var equal, different, extraApprovals, approvals int
	noAnswer := map[string]int{}
	var wg sync.WaitGroup
	next := make(chan testCase)
	for range 2 * runtime.NumCPU() {
		wg.Go(func() {
			for c := range next {
				got, err := Check(w.input(c))
				want := w.shell(t, c)
				mu.Lock()
				switch {
				case errors.Is(err, guards.ErrNoAnswer):
					noAnswer[err.Error()]++
					if strings.HasPrefix(c.name, "cost-") {
						t.Errorf("%s: no answer for a measured line: %v", c.name, err)
					}
				case err != nil || want.code != 0 || want.stdout != got.Stdout || want.stderr != "":
					different++
					if strings.Contains(got.Stdout, `"allow"`) && !strings.Contains(want.stdout, `"allow"`) {
						extraApprovals++
					}
					if different <= 40 {
						t.Errorf("%s: answers differ\n input  %.600q\n env    %v\n script %d %q %q\n go     %q %v", c.name, c.payload, c.env, want.code, want.stdout, want.stderr, got.Stdout, err)
					}
				default:
					equal++
					if strings.Contains(got.Stdout, `"allow"`) {
						approvals++
					}
				}
				mu.Unlock()
			}
		})
	}
	for _, c := range cases {
		next <- c
	}
	close(next)
	wg.Wait()
	if after := w.listing(t); after != before {
		t.Errorf("files changed\n before %s\n after %s", before, after)
	}
	none := 0
	for why, n := range noAnswer {
		none += n
		t.Logf("no answer: %d %s", n, why)
	}
	t.Logf("cases %d, equal %d (approvals %d), no answer %d, different %d, approvals by Go without the script %d", len(cases), equal, approvals, none, different, extraApprovals)
	if different > 0 {
		t.Errorf("%d cases differ", different)
	}
}

func TestGoAloneOnEveryCase(t *testing.T) {
	w := newWorld(t)
	var wg sync.WaitGroup
	cases := generated()
	for part := range 8 {
		wg.Go(func() {
			for i := part; i < len(cases); i += 8 {
				if _, err := Check(w.input(cases[i])); err != nil && !errors.Is(err, guards.ErrNoAnswer) {
					t.Errorf("%s: %v", cases[i].name, err)
				}
			}
		})
	}
	wg.Wait()
}

func TestCost(t *testing.T) {
	if os.Getenv("P3_COST") == "" {
		t.Skip("asked for with P3_COST")
	}
	w := newWorld(t)
	self := func() time.Duration {
		var u syscall.Rusage
		if err := syscall.Getrusage(syscall.RUSAGE_SELF, &u); err != nil {
			t.Fatal(err)
		}
		return time.Duration(u.Utime.Nano() + u.Stime.Nano())
	}
	const rounds, goRounds = 20, 2000
	for i, line := range costLines {
		c := testCase{name: "cost", payload: call(line, map[string]any{"cwd": "@W@"})}
		var script time.Duration
		for range rounds {
			script += w.shell(t, c).cpu
		}
		in := w.input(c)
		start := self()
		for range goRounds {
			if _, err := Check(in); err != nil {
				t.Fatal(err)
			}
		}
		t.Logf("line %d: script %d us, go %d us of processor time per call", i+1, (script / rounds).Microseconds(), ((self() - start) / goRounds).Microseconds())
	}
}
