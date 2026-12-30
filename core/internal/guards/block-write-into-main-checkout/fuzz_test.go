package maincheckout

import (
	"encoding/json"
	"math/rand/v2"
	"os"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

var (
	fuzzPlaces = []string{
		"{ROOT}/primary", "{ROOT}/primary/f", "{ROOT}/wt/f", "{ROOT}/primary/a.txt", "../primary/f", "f", "a b", "somedir", "dirlink", "dirlink/f", "link-to-primary.txt",
		"/dev/null", "/tmp/f", "~/f", "$HOME/f", "$X", "${X:-f}", "$(pwd)/f", "`pwd`", ".", "..", "/", "-", "--", "'q r'", `"d $Y"`, `e\ f`, `$'\x41b'`, "*.txt", "{a,b}", "{1..3}",
		"{ROOT}/swrepo/f", "{ROOT}/featprimary/f", "{ROOT}/pri?ary/f", "''", "ä", "{}", "$(echo x)", "<(ls)", "{ROOT}/wt/../primary/f", "{ROOT}/primary/{a,b}", "~", "$PWD/f", "&1", "HEAD", "main",
	}
	fuzzVerbs = []string{
		"touch", "rm", "rm -rf", "cp", "cp -t", "cp -T", "mv", "mv -t", "ln -s", "ln -sfn", "tee", "tee -a", "truncate -s 0", "truncate -r", "sed -i p", "sed -n p", "sed -i.b -e p", "install", "install -d", "install -t",
		"rsync -a", "dd", "dd if=/dev/zero of={ROOT}/primary/f", "tar -xf a -C", "tar -cf", "tar xf", "tar cfC", "mkdir", "echo", "cat", "ls", "true", "cd", "cd -P", "pushd", "popd", "eval", "bash", "bash -c", "sh -ec", "source",
		"git commit -m", "git -C {ROOT}/primary commit", "git -C", "git status", "git add", "git push origin", "git checkout", "git fetch", "git pull --ff-only", "git branch", "git tag", "git config", "git remote", "git clean", "git worktree add", "git stash", "git --git-dir={ROOT}/primary/.git add",
		"GIT_DIR={ROOT}/primary/.git git log", "find . -name", "find . -delete", "printf", "exit", "return", ":", "test -f", "[ -f", "[[ -f", "python3", "export", "HOME=/x", "A=b", "unset", "alias",
	}
	fuzzWraps = []string{
		"", "", "", "", "", "", "", "env ", "env -i A=b ", "env -C {ROOT}/primary ", "env -S ", "sudo ", "sudo -u root ", "sudo -D {ROOT}/primary ", "sudo -R {ROOT}/primary ", "chroot {ROOT}/primary ", "xargs ", "xargs -I{} ", "nohup ", "nice -n 5 ", "timeout 5 ",
		"time ", "time -p ", "command ", "command -v ", "exec ", "builtin ", "stdbuf -oL ", "! ", "A=b ", "coproc ", "doas ", "flock l ", "setsid ", "/usr/bin/", "\\",
	}
	fuzzJoins   = []string{"; ", " && ", " || ", " | ", " & ", "\n", " |& ", ";", " \\\n&& ", "\n\n", " ; # c\n", "\t;\t"}
	fuzzRedirs  = []string{" > ", " >> ", " 2> ", " &> ", " >| ", " <> ", " < ", " >& ", ">", " 2>&1 > ", " <<< ", " >\\\n"}
	fuzzFrames  = []string{"@", "@", "@", "@", "(@)", "{ @; }", "if @; then @; fi", "for i in 1 2; do @; done", "while @; do @; done", "case x in x) @ ;; esac", "f() { @; }; f", "$(@)", "echo \"$(@)\"", "`@`", "bash -c '@'", "bash -c \"@\"", "eval \"@\"", "cat <<EOF\n@\nEOF", "cat <<'EOF' > /dev/null\n@\nEOF\n@", "bash <<EOF\n@\nEOF", "(@) & @", "cat <(@)", "[[ -n $(@) ]]", "echo \"${x:-$(@)}\"", "  @  "}
	fuzzEngines = []string{"", "", "", "ast", "both"}
	fuzzLocales = []string{"", "", "C", "en_US.UTF-8"}
	fuzzNoise   = []string{"'", `"`, `\`, "$", "`", "(", ")", "{", "}", ";", "&", "|", "<", ">", "#", " ", "\n", "\t", "!", "*", "~", "=", "\r", "\u00a0", "ü", "\x01", "[", "]", "<<", "$(", "${", "$((", "))", "$'", "&&", "-", "/", "EOF", "\\\n"}
)

type bytePicker struct{ data []byte }

func (p *bytePicker) next(n int) int {
	if len(p.data) == 0 {
		return 0
	}
	v := int(p.data[0])
	p.data = p.data[1:]
	return v % n
}

func (p *bytePicker) of(list []string) string { return list[p.next(len(list))] }

func (p *bytePicker) simple(b *strings.Builder) {
	b.WriteString(p.of(fuzzWraps) + p.of(fuzzVerbs))
	for range p.next(4) {
		b.WriteString(" " + p.of(fuzzPlaces))
	}
	if p.next(4) == 1 {
		b.WriteString(p.of(fuzzRedirs) + p.of(fuzzPlaces))
	}
}

func (p *bytePicker) command(depth int) string {
	var b strings.Builder
	for i := range 1 + p.next(3) {
		if i > 0 {
			b.WriteString(p.of(fuzzJoins))
		}
		frame := "@"
		if depth > 0 {
			frame = p.of(fuzzFrames)
		}
		if frame == "@" {
			p.simple(&b)
			continue
		}
		for j, part := range strings.Split(frame, "@") {
			if j > 0 {
				b.WriteString(p.command(depth - 1))
			}
			b.WriteString(part)
		}
	}
	return b.String()
}

func fuzzCase(data []byte) testCase {
	p := &bytePicker{data}
	c := testCase{Name: "fuzz", Layout: "r9", Modes: "d", Env: map[string]string{}}
	if e := p.of(fuzzEngines); e != "" {
		c.Env["BWIMC_ENGINE"] = e
	}
	if l := p.of(fuzzLocales); l != "" {
		c.Env["LANG"] = l
	}
	c.Modes = p.of([]string{"d", "d", "d", "s"})
	tool := p.of([]string{"Bash", "Bash", "Bash", "Bash", "Bash", "Bash", "Bash", "PowerShell"})
	noise := p.next(4)
	folder := []string{"{ROOT}/wt", "{ROOT}/wt", "{ROOT}/primary", "{ROOT}/user"}[p.next(4)]
	cmd := p.command(2)
	if noise == 3 {
		for range 1 + p.next(3) {
			at := 0
			if len(cmd) > 0 {
				at = (p.next(256)*256 + p.next(256)) % len(cmd)
			}
			for at > 0 && cmd[at]&0xc0 == 0x80 {
				at--
			}
			cmd = cmd[:at] + p.of(fuzzNoise) + cmd[at:]
		}
	}
	in, _ := json.Marshal(map[string]any{"tool_name": tool, "tool_input": map[string]string{"command": cmd, "cwd": folder}})
	c.In = string(in)
	return c
}

func FuzzSameAnswerAsScript(f *testing.F) {
	needScript(f)
	b := newBench(f)
	b.limit = 7 * time.Second
	b.root(f, "r9")
	for i := range 8 {
		f.Add(randomBytes(uint64(i)))
	}
	f.Fuzz(func(t *testing.T, data []byte) {
		if len(data) > 200 {
			t.Skip()
		}
		c := fuzzCase(data)
		x := b.call(t, c, c.Modes[0])
		want, got := b.script(t, x), b.port(x)
		if want == tooSlow {
			t.Skip(want)
		}
		if got != want && !fromFence(want) && !leftToScript(c, got) {
			t.Errorf("mode %s, env %v\ninput  %s\nscript %s\nport   %s", c.Modes, c.Env, c.In, clip(want, 900), clip(got, 900))
		}
	})
}

func randomBytes(seed uint64) []byte {
	r := rand.New(rand.NewPCG(seed, 13011))
	data := make([]byte, 60+r.IntN(140))
	for i := range data {
		data[i] = byte(r.UintN(256))
	}
	return data
}

func TestRandomCommands(t *testing.T) {
	needScript(t)
	b := newBench(t)
	b.root(t, "r9")
	seed, limit := uint64(1), 5*time.Second
	if first, seconds, ok := strings.Cut(os.Getenv("MAINCHECKOUT_RANDOM"), ","); ok {
		s, errS := strconv.ParseUint(first, 10, 64)
		n, errN := strconv.Atoi(seconds)
		if errS != nil || errN != nil {
			t.Fatal("MAINCHECKOUT_RANDOM is not <first seed>,<seconds>")
		}
		seed, limit = s, time.Duration(n)*time.Second
	}
	end := time.Now().Add(limit)
	var mu sync.Mutex
	var wg sync.WaitGroup
	n, differ := 0, 0
	for range 4 {
		wg.Go(func() {
			for time.Now().Before(end) {
				mu.Lock()
				s := seed
				seed++
				mu.Unlock()
				c := fuzzCase(randomBytes(s))
				x := b.call(t, c, c.Modes[0])
				want, got := b.script(t, x), b.port(x)
				mu.Lock()
				n++
				if got != want && !fromFence(want) && !leftToScript(c, got) {
					if differ++; differ <= 15 {
						t.Errorf("seed %d, mode %s, env %v\ninput  %s\nscript %s\nport   %s", s, c.Modes, c.Env, c.In, clip(want, 700), clip(got, 700))
					}
				}
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	t.Logf("%d compared, %d differ, next seed %d", n, differ, seed)
}
