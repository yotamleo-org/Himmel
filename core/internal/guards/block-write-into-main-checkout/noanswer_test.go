package maincheckout

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestNoAnswerForACallIntoALibrary(t *testing.T) {
	needScript(t)
	in := []byte(`{"tool_name":"Bash","tool_input":{"command":"bash -c 'source lib.sh; some_fn /a/b'"}}`)
	dir := t.TempDir()
	r, err := Check(Input{JSON: in, Env: []string{"PATH=/usr/bin:/bin", "HOME=" + dir}, Dir: dir, Scripts: hooksDir(t)})
	if !errors.Is(err, ErrNoAnswer) || !r.Refuse {
		t.Errorf("%+v, %v; want no answer", r, err)
	}
}

func TestNoAnswerWithoutATool(t *testing.T) {
	tools := []string{"dirname", "jq", "git", "cat"}
	ask := func(without string) error {
		dir := t.TempDir()
		for _, name := range tools {
			if name == without {
				continue
			}
			path, err := exec.LookPath(name)
			if err != nil {
				t.Skip(err)
			}
			if err := os.Symlink(path, filepath.Join(dir, name)); err != nil {
				t.Fatal(err)
			}
		}
		in := []byte(`{"tool_name":"Bash","tool_input":{"command":"ls"}}`)
		r, err := Check(Input{JSON: in, Env: []string{"PATH=" + dir}, Dir: dir, Scripts: hooksDir(t)})
		if err != nil && !r.Refuse {
			t.Errorf("without %q: a call without an answer counts as allowed", without)
		}
		return err
	}
	if err := ask(""); err != nil {
		t.Errorf("all tools there: %v", err)
	}
	for _, name := range tools {
		if err := ask(name); !errors.Is(err, ErrNoAnswer) {
			t.Errorf("without %s: %v, want no answer", name, err)
		}
	}
}
