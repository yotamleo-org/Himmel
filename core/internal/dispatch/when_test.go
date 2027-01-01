package dispatch

import (
	"encoding/json"
	"reflect"
	"slices"
	"strings"
	"testing"

	"himmel/core/internal/guards"
	"himmel/core/internal/integrity"
)

func TestParseCommandIsSureOnlyOfPlainCalls(t *testing.T) {
	for _, c := range []string{
		"ls -la", `rg "a b" core && cat x | wc -l`,
		"echo 'bash -c rm' > out 2>&1", "cd d; rm -rf e", "grep 'a$' x", "cat a\ncat b", "echo \"a\nb\"",
	} {
		if _, sure := parseCommand(c, new(guards.Shared).File); !sure {
			t.Errorf("%q: unsure", c)
		}
	}
	for _, c := range []string{
		"", "bash -c 'rm x'", "sh x.sh", "eval rm", ". x", "env rm x", "sudo rm x", "xargs rm", "find . -exec rm {} +",
		"timeout 1 rm x", "command rm x", "python3 -c 1", "gh pr create", "./ls", "/bin/ls", `l\s`, `echo a\ b`, `echo "a\"b"`,
		"$X y", "echo $X", "echo $(rm x)", "echo `rm x`", "cat <(rm x)", "echo $((1))", "echo $'a'", `echo $"a"`,
		"cat *.pem", "cat .en?", "cat [.]env", "cat {a,b}", "cat ~/x", "echo a=~/x", "A=1 ls", "PATH=. ls", "A=1",
		"ls () { rm x; }", "(rm x)", "{ rm x; }", "if ls; then rm x; fi", "for f in a; do cat a; done", "time ls",
		"[ -v 'a[$(rm x)]' ]", "printf -v 'a[$(rm x)]' 1", "export A=1", "cat <<E\nrm\nE", "cat <<<rm", "ls > $f",
		"ls {fd}>x", "ls # rm", "ls\n# rm", "git -c a.b=!rm status", "git push", "git fetch --upload-pack=rm",
		"git --exec-path=. status", "git status --short", "git -C d log -1", "git diff", "rg --pre sh x", "rg --pre=sh x", "rg --hostname-bin sh x", "ls \r", "ls ü",
		"ls\x00rm", "ls |& bash", "ls & sh", "ls && sh", "ls ||", "cat =ls", "cat ^x", "cat a#",
		"make x", "npm run x", "tar -xf a --checkpoint-action=exec=rm", "sed e x", "git x", "git log | make",
		"grep --filter=*:rm x y", "grep --pager=rm x", "grep --pag=rm x", "grep --view=rm x", "grep --config=c x", "grep ---c x",
		"cat $=X", "cat $~X", `cat "$^X"`, "cat d/$=X", "cat a$", `grep "a$" x`,
	} {
		if p, sure := parseCommand(c, new(guards.Shared).File); sure {
			t.Errorf("%q: sure, %+v", c, p)
		}
	}
}

func TestWhenMatches(t *testing.T) {
	for _, c := range []struct {
		when    When
		command string
		want    bool
	}{
		{When{Programs: []string{"rm"}}, "ls; rm x", true},
		{When{Programs: []string{"rm"}}, `'r'm x`, true},
		{When{Programs: []string{"rm"}}, "echo rm", false},
		{When{Flags: []string{"-f"}}, "rm -rf x", true},
		{When{Flags: []string{"-f"}}, "rm --force x", false},
		{When{Flags: []string{"--force"}}, "rm --force x", true},
		{When{Flags: []string{"--force"}}, "cp --for a b", true},
		{When{Flags: []string{"--force"}}, "cp --force=yes a b", true},
		{When{Flags: []string{"--force"}}, "cp -- a b", false},
		{When{Paths: []string{".env"}}, "cat d/.env", true},
		{When{Paths: []string{".env"}}, `cat .e""nv`, true},
		{When{Paths: []string{".env"}}, "ls > .env", true},
		{When{Paths: []string{".env"}}, "cat a", false},
		{When{Paths: []string{".env"}}, "cat d/.ENV", true},
		{When{Paths: []string{"d/x"}}, "cat d/./x", true},
		{When{Paths: []string{".env"}}, "cd d && cat a", true},
	} {
		p, sure := parseCommand(c.command, new(guards.Shared).File)
		if !sure || c.when.matches(p) != c.want {
			t.Errorf("%+v on %q: sure %v, want %v", c.when, c.command, sure, c.want)
		}
	}
}

func TestIndexRefusesATriggerThatCannotBeRead(t *testing.T) {
	const index = `{"format":1,"groups":[{"id":"e","event":"PreToolUse","members":[{"guard":"g","script":"scripts/hooks/g.sh","when":?}]}]}`
	for _, when := range []string{`{}`, `{"programs":[""]}`, `{"flags":["force"]}`, `{"flags":["--"]}`, `{"flags":["--a=b"]}`, `{"program":["rm"]}`} {
		if _, err := DecodeIndex([]byte(strings.Replace(index, "?", when, 1))); err == nil {
			t.Errorf("%s: accepted", when)
		}
	}
	if _, err := DecodeIndex([]byte(strings.Replace(index, "?", `{"programs":["rm"]}`, 1))); err != nil {
		t.Error(err)
	}
}

// refusedCalls and passedCalls are replayed with every trigger below; a row of
// replay refuses each of the first and none of the second.
var refusedCalls = []string{
	"rm x", "ls; rm x", "ls && rm -r x", "true | rm x", "cat secret", "cat d/secret.txt", "echo x > secret",
	"cp --force a b", "bash -c 'cat secret'", "X=secret; cat $X", "cat <<E\nsecret\nE", "ls # secret",
}

var passedCalls = []string{
	"ls -la", "pwd", "rg x core", "cat a | wc -l", `cat se""cret`, "cd d && cat a", "cp -f a b", "env rm x", "cat s*",
}

// handBack is a Go check that leaves every answer to its script.
func handBack(guards.Input, string) (guards.Decision, error) {
	return guards.Decision{}, guards.ErrNoAnswer
}

// stand records handBack as the Go check of the script as it is now, and trigger
// as the one that was compared with it.
func (p *portTrial) stand(name, trigger string) {
	p.t.Helper()
	rel := "scripts/hooks/" + name
	check := port{answer: handBack, files: []guards.PortedFile{{Path: rel, Blob: integrity.GitBlobSHA1(p.read(rel))}}}
	if trigger != "" {
		if err := json.Unmarshal([]byte(trigger), &check.trigger); err != nil {
			p.t.Fatal(err)
		}
	}
	ports[name] = check
}

// replay answers every call with the rows' triggers and without them, and gives
// the calls whose answers or lists differ and the number of checks that were
// left out.
func replay(t *testing.T, when map[string]string) (differ []string, left int) {
	t.Helper()
	p := newPortTrial(t, 5000, handBack)
	refusal := func(patterns string) string {
		return "IFS= read -r -d '' p\ncase $p in " + patterns + ") echo refused >&2; exit 2;; esac\nexit 0\n"
	}
	p.write("scripts/hooks/remove.sh", refusal(`*'"command":"rm '*|*'; rm '*|*'&& rm '*|*'| rm '*`))
	p.write("scripts/hooks/path.sh", refusal(`*secret*`))
	p.write("scripts/hooks/force.sh", refusal(`*' --force '*`))
	p.chain = []string{"remove.sh", "path.sh", "force.sh"}
	for _, name := range p.chain {
		p.stand(name, when[name])
	}
	for _, command := range slices.Concat(refusedCalls, passedCalls) {
		var quoted strings.Builder
		encoder := json.NewEncoder(&quoted)
		encoder.SetEscapeHTML(false)
		if err := encoder.Encode(command); err != nil {
			t.Fatal(err)
		}
		p.command = quoted.String()[1 : quoted.Len()-2]
		answer := func(triggers map[string]string) Entry {
			p.when = triggers
			p.record()
			e, err := p.run()
			if err != nil {
				t.Fatalf("%q: %v", command, err)
			}
			return e
		}
		all, some := answer(nil), answer(when)
		if refused := slices.Contains(refusedCalls, command); all.Deny != refused {
			t.Errorf("%q without triggers: refused %v, want %v", command, all.Deny, refused)
		}
		for i := range some.Ran {
			if some.Ran[i].Left {
				left++
				some.Ran[i].Left = false
			}
		}
		if !reflect.DeepEqual(all, some) {
			differ = append(differ, command)
		}
	}
	return differ, left
}

func TestReplayWithAndWithoutTriggers(t *testing.T) {
	when := map[string]string{
		"remove.sh": `{"programs":["rm"]}`,
		"path.sh":   `{"paths":["secret"]}`,
		"force.sh":  `{"flags":["--force"]}`,
	}
	differ, left := replay(t, when)
	if len(differ) > 0 || left == 0 {
		t.Errorf("answers differ on %q; %d checks left out", differ, left)
	}
	when["path.sh"] = `{"paths":["secret.txt"]}`
	if differ, _ := replay(t, when); !slices.Contains(differ, "cat secret") {
		t.Errorf("a trigger that is too narrow went unseen: %q", differ)
	}
}

func TestATriggerLeavesOutOnlyAComparedScriptInAKnownFolder(t *testing.T) {
	p := newPortTrial(t, 5000, handBack)
	p.write("scripts/hooks/path.sh", "exit 0\n")
	p.chain = []string{"path.sh"}
	p.when = map[string]string{"path.sh": `{"paths":["secret"]}`}
	leftOut := func(want bool, what string) {
		t.Helper()
		p.record()
		if e, err := p.run(); err != nil || len(e.Ran) != 1 || e.Ran[0].Left != want {
			t.Errorf("%s: %+v, %v", what, e, err)
		}
	}
	leftOut(false, "a script without a Go check")
	p.stand("path.sh", "")
	leftOut(false, "a compared script, but not its trigger")
	p.stand("path.sh", `{"paths":["secret","key"]}`)
	leftOut(false, "another trigger than the compared one")
	p.stand("path.sh", p.when["path.sh"])
	leftOut(true, "a compared script and trigger")
	p.cwd = "/x/secret"
	leftOut(false, "a call made in a folder the row names")
	p.cwd = ""
	leftOut(false, "a call without a folder")
	p.cwd = p.dir
	p.write("scripts/hooks/path.sh", "exit 0 # changed\n")
	leftOut(false, "a script changed since it was compared")
}
