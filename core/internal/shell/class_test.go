package shell

import (
	"os/exec"
	"runtime"
	"strings"
	"testing"
)

func TestClassesAsBash(t *testing.T) {
	if testing.Short() {
		t.Skip("runs bash")
	}
	have, err := exec.Command("locale", "-a").Output()
	if err != nil {
		t.Fatal(err)
	}
	runes := []rune{0x85, 0xa0, 0xe9, 0x301, 0x5d0, 0x660, 0x903, 0x1680, 0x2000, 0x2006, 0x2007, 0x2008, 0x200a, 0x200b,
		0x2028, 0x202f, 0x205f, 0x2160, 0x24b6, 0x3000}
	ask := `for c; do s=n; a=n; [[ $c == [[:space:]] ]] && s=y; [[ $c =~ ^[[:alnum:]]$ ]] && a=y; printf %s "$s$a "; done`
	for _, name := range []string{"C", "C.UTF-8", "en_US.UTF-8", "UTF-8"} {
		known := strings.ReplaceAll(strings.ToLower(string(have)), "-", "")
		if name != "C" && name != "UTF-8" && !strings.Contains(known, strings.ReplaceAll(strings.ToLower(name), "-", "")) {
			continue
		}
		args := []string{"-c", ask, "bash"}
		for _, r := range runes {
			args = append(args, string(r))
		}
		cmd := exec.Command("/bin/bash", args...)
		env := []string{"LC_ALL=" + name}
		cmd.Env = env
		out, err := cmd.Output()
		if err != nil {
			t.Fatal(name, err)
		}
		got := strings.Fields(string(out))
		if len(got) != len(runes) {
			t.Fatalf("%s: bash said %q", name, out)
		}
		loc := LocaleFrom(env)
		for i, r := range runes {
			if !loc.Unsure(string(r)) {
				if space := loc.IsSpace(r); space != (got[i][0] == 'y') {
					t.Errorf("%s U+%04X: space %v, bash says otherwise", name, r, space)
				}
				if re := NewERE(`[[:space:]]`).Match(loc, string(r)); loc.UTF8 && re != (got[i][0] == 'y') {
					t.Errorf("%s U+%04X: pattern space %v, bash says otherwise", name, r, re)
				}
			}
			if alnum := loc.IsAlnum(r); runtime.GOOS == "linux" && alnum != (got[i][1] == 'y') && !loc.Unsure(string(r)) {
				t.Errorf("%s U+%04X: alnum %v, bash says otherwise", name, r, alnum)
			}
		}
	}
}
