package dockerprivesc

import (
	"errors"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-docker-privesc.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	w := scripttest.NewWorld(t, s)
	answered := 0
	for _, text := range []string{
		"ls -la",
		"git log --oneline -5",
		"docker ps",
		"docker run --privileged x",
		"dock''er run -v /etc:/x img",
		"podman run -v $PWD:/x img",
		"",
	} {
		c := scripttest.Case{Tool: "Bash", Command: &text}
		handed := false
		s.Check = func(in guards.Input) (guards.Decision, error) {
			d, err := Check(in)
			handed = errors.Is(err, guards.ErrNoAnswer)
			return d, err
		}
		got := scripttest.NewWorld(t, s).Go(c)
		if handed {
			continue
		}
		answered++
		want := w.Shell(t, c, time.Minute)
		if want != got {
			t.Errorf("%q: answers differ\n script %+v\n go     %+v", text, want, got)
		}
	}
	if answered == 0 {
		t.Error("no case was answered in Go")
	}
}

// Commands with and without the two names, in several languages, and mixtures.
func TestSameAnswerOnMixedCommands(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-docker-privesc.sh")
	if err != nil {
		t.Fatal(err)
	}
	var cases []scripttest.Case
	for i, cmd := range []string{
		"ls -la /etc",
		"git commit -m 'run it in a container'",
		"do cker run --privileged x",
		"DOCKER run --privileged x",
		"d\\\nocker run --privileged x",
		"docker-compose run -v /etc:/x web",
		"podman-compose -f a.yml run --privileged web",
		"compose run -v /etc:/x web",
		"dock\ner run --privileged x",
		"kubectl run --privileged x",
		"sudo -u root sh -c 'id'",
		"echo \"a b\" | tr a b > /tmp/x",
		"cat <<'EOF'\n-v /:/host\nEOF",
		"caf\u00e9 --cap-add=ALL",
	} {
		for _, tool := range []string{"Bash", "PowerShell", "Read"} {
			for lang, env := range map[string]map[string]string{"none": {"LANG": ""}, "ctype": {"LANG": "", "LC_CTYPE": "C.UTF-8"}, "utf8": {}} {
				cases = append(cases, scripttest.Case{Name: fmt.Sprintf("%d %s %s", i, tool, lang), Tool: tool, Command: &cmd, Env: env})
			}
		}
	}
	for name, input := range map[string]string{
		"empty": "", "no command": `{"tool_name":"Bash","tool_input":{}}`, "no input": `{"tool_name":"Bash"}`,
		"null": `{"tool_name":"Bash","tool_input":{"command":null}}`, "false": `{"tool_name":"Bash","tool_input":{"command":false}}`,
		"number": `{"tool_name":"Bash","tool_input":{"command":5}}`, "list": `{"tool_name":"Bash","tool_input":{"command":["docker"]}}`,
		"torn": `{"tool_name":"Bash","tool_input":{"command":"ls`,
	} {
		cases = append(cases, scripttest.Case{Name: name, Input: input})
	}
	cases = append(cases, scripttest.Mix(cases, 400, 11625, "Bash", "PowerShell")...)
	answered, refused := scripttest.AnsweredAlike(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check}, cases)
	t.Logf("%d cases: %d answered in Go, %d refused", len(cases), answered, refused)
	if answered < 100 {
		t.Errorf("only %d of %d cases were answered in Go", answered, len(cases))
	}
}

func TestNoAnswerForSpecialBlanks(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/block-docker-privesc.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	handed := false
	s.Check = func(in guards.Input) (guards.Decision, error) {
		d, err := Check(in)
		handed = errors.Is(err, guards.ErrNoAnswer)
		return d, err
	}
	w := scripttest.NewWorld(t, s)
	for _, tool := range []string{"Bash", "PowerShell"} {
		for _, blank := range []string{" ", "\v", "\f", "\u0085", "\u00a0", "\u1680", "\u2000", "\u2003", "\u2007", "\u200a", "\u2028", "\u2029", "\u202f", "\u205f", "\u3000"} {
			text := "ls" + blank + "x"
			w.Go(scripttest.Case{Tool: tool, Command: &text})
			if handed != (blank != " ") {
				t.Errorf("%s %q: handed to the script = %v", tool, text, handed)
			}
		}
	}
}
