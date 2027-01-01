package blockeditlivesettings

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"himmel/core/internal/guards"
)

// Promise: without shfmt the refusal names the command that installs it on macOS, Ubuntu and Arch.
func TestMissingShfmtNamesTheCommand(t *testing.T) {
	dir, tools := t.TempDir(), t.TempDir()
	for _, name := range []string{"dirname", "jq", "git", "cat", "realpath", "python3"} {
		path, err := exec.LookPath(name)
		if err != nil && (name == "realpath" || name == "python3") {
			continue
		}
		if err != nil {
			t.Skip(err)
		}
		if err := os.Symlink(path, filepath.Join(tools, name)); err != nil {
			t.Fatal(err)
		}
	}
	in := []byte(`{"tool_name":"Bash","tool_input":{"command":"cat >> notes.md <<'EOF'\n- avoided ~/.claude/settings.json\nEOF"},"cwd":"` + dir + `"}`)
	r, err := Check(guards.Input{Payload: in, Env: []string{"PATH=" + tools, "HOME=" + dir}, Dir: dir}, filepath.Dir(suite(t).Script))
	if err != nil || !r.Refuse {
		t.Fatalf("%+v, %v; want a refusal", r, err)
	}
	if strings.Contains(r.Message, noCanonText) {
		t.Skip("this machine has no path resolver that the check accepts")
	}
	for _, want := range []string{"shfmt", "brew install shfmt", "sudo apt-get install -y shfmt", "sudo pacman -S shfmt"} {
		if !strings.Contains(r.Message, want) {
			t.Errorf("no %q in %q", want, r.Message)
		}
	}
}
