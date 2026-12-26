package cli

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInstalledRuntimeIsTheActiveOne(t *testing.T) {
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	base := filepath.Join(home, ".himmel")
	runtime := filepath.Join(base, "runtime")
	active := filepath.Join(runtime, "store", strings.Repeat("a", 64), "himmel")
	other := filepath.Join(runtime, "store", strings.Repeat("b", 64), "himmel")
	for _, p := range []string{active, other, filepath.Join(base, "installed")} {
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	args := []string{"--harness", "claude", "--event", "PreToolUse"}
	env := []string{"CLAUDE_PROJECT_DIR=/p"}
	if err := os.Symlink(other, filepath.Join(runtime, "current")); err != nil {
		t.Fatal(err)
	}
	if o, err := parseHook(args, env, home); err == nil {
		t.Errorf("without an active link no runtime is selected: %q", o.Project)
	}
	if err := os.Symlink(active, filepath.Join(runtime, "active")); err != nil {
		t.Fatal(err)
	}
	o, err := parseHook(args, env, home)
	if err != nil || o.Project != filepath.Dir(active) || o.ReleaseHome != base || o.Config.Project != "/p" {
		t.Fatalf("project %q release home %q config project %q err %v", o.Project, o.ReleaseHome, o.Config.Project, err)
	}
}
