package shell

import (
	"strings"
	"testing"

	"mvdan.cc/sh/v3/syntax"
)

func readLine(command string) *Line {
	return ReadLine(command, func() (*syntax.File, error) { return Parse(strings.NewReader(command)) }, "/h/u", true)
}

func TestReadLine(t *testing.T) {
	t.Parallel()
	for _, c := range []struct {
		command      string
		gh           bool
		unsure, open bool
	}{
		{command: `ls -la`},
		{command: `[ -f x ] && ls`},
		{command: `gh pr view 1`, gh: true},
		{command: `/usr/bin/GH pr view`, gh: true},
		{command: `g""h pr view`, gh: true},
		{command: `g\h pr view`, gh: true},
		{command: `sudo env A=1 gh pr view`, gh: true},
		{command: `echo "$(gh pr view)"`, gh: true, open: true},
		{command: `cat <(gh pr view)`, gh: true, open: true},
		{command: `a[$(gh)]=1`, gh: true, open: true},
		{command: "cat <<E\n$(gh)\nE", gh: true},
		{command: "cat <<'E'\na * b\nE"},
		{command: `f() { gh; }; f`, gh: true},
		{command: `tmux send-keys 'g""h pr'`, gh: true, unsure: true},
		{command: `rm "$D"`, open: true},
		{command: `rm himmel_tm?`, open: true},
		{command: `$X pr view`, unsure: true},
		{command: `"$(echo g)h" pr`, unsure: true},
		{command: `g? pr`, unsure: true},
		{command: `bash -c 'ls'`, unsure: true},
		{command: `timeout 5 sh x`, unsure: true},
		{command: `find . -exec python3.12 {} ';'`, unsure: true},
		{command: `eval ls`, unsure: true},
		{command: `. ./x`, unsure: true},
		{command: `command . ./x`, unsure: true},
		{command: `echo x | xargs rm`, unsure: true},
		{command: `sudo $CMD`, unsure: true},
		{command: `env -S 'g""h pr'`, gh: true, unsure: true},
		{command: `env -vS 'g""h pr'`, gh: true, unsure: true},
		{command: `env -iS 'g""h pr'`, gh: true, unsure: true},
		{command: `env --split 'g""h pr'`, gh: true, unsure: true},
		{command: `env --s='g""h pr'`, gh: true, unsure: true},
		{command: `env -i gh pr`, gh: true},
		{command: `env --unset=A gh pr`, gh: true},
		{command: `find . -exec $X ';'`, unsure: true},
		{command: `echo "unterminated`, unsure: true},
		{command: "ls\r", unsure: true},
		{command: strings.Repeat("a", maxLine+1), unsure: true},
		{command: strings.Repeat("echo $(", 40) + "ls" + strings.Repeat(")", 40), open: true},
	} {
		l := readLine(c.command)
		if (l.Unsure != "") != c.unsure || (!c.unsure && l.Open != c.open) {
			t.Errorf("%.60q: unsure %q, open %v", c.command, l.Unsure, l.Open)
		}
		if l.Mentions("gh") != c.gh {
			t.Errorf("%.60q: mentions gh is %v", c.command, !c.gh)
		}
	}
}

func TestLineParts(t *testing.T) {
	t.Parallel()
	l := readLine(`X=1 cat ~/Himmel_tmp/a 2>out`)
	if len(l.Calls) != 1 || len(l.Calls[0].Argv) != 2 || l.Calls[0].Assigns[0] != "X" {
		t.Fatalf("calls: %+v", l.Calls)
	}
	if len(l.Redirects) != 1 || l.Redirects[0].Word.Values[0].Text != "out" {
		t.Fatalf("redirects: %+v", l.Redirects)
	}
	if !l.Contains("himmel_tmp") || !l.Contains("/h/u/") || l.Contains("absent") {
		t.Error("Contains")
	}
}
