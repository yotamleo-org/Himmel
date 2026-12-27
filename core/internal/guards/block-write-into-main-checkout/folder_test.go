package maincheckout

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// The names are put together by hand: filepath.Join would read their "..".
func TestFolderNamesAreReadAsBashReadsThem(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{"a/sub", "a/only", "b/here"} {
		if err := os.MkdirAll(filepath.Join(root, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := errors.Join(os.Symlink("../a/sub", filepath.Join(root, "b/link")),
		os.WriteFile(filepath.Join(root, "b/file"), nil, 0o600)); err != nil {
		t.Fatal(err)
	}
	g := &guard{dir: root}
	for _, name := range []string{
		"a/sub", "a/sub/..", "a/sub/../only", "b/link", "b/link/..", "b/link/../only",
		"b/link/../here/..", "b/link/../only/..", "b/nothing/..", "b/file/..", "b/here/../nothing",
		"b/link/../only/../sub",
	} {
		for flag, enter := range map[string]func(string) (string, bool){"-P": g.enter, "-L": g.enterLogical} {
			p := root + "/" + name
			out, scriptErr := exec.Command("bash", "-c", `cd -- "$1" 2>/dev/null && pwd `+flag, "bash", p).Output()
			want := strings.TrimSuffix(string(out), "\n")
			got, ok := enter(p)
			if ok != (scriptErr == nil) || ok && got != want {
				t.Errorf("%s, pwd %s: %q, %t; bash %q, %v", name, flag, got, ok, want, scriptErr)
			}
		}
	}
}
