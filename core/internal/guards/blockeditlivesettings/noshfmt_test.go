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
	resolver := false
	for _, name := range []string{"dirname", "jq", "git", "cat", "realpath", "python3"} {
		path, err := exec.LookPath(name)
		if name == "realpath" && err == nil {
			err = exec.Command(path, "-m", "/no/such/place").Run()
		}
		if name == "realpath" || name == "python3" {
			if err != nil {
				continue
			}
			resolver = true
		}
		if err != nil {
			t.Skip(err)
		}
		if err := os.Symlink(path, filepath.Join(tools, name)); err != nil {
			t.Fatal(err)
		}
	}
	if !resolver {
		t.Skip("neither realpath -m nor python3")
	}
	in := []byte(`{"tool_name":"Bash","tool_input":{"command":"cat >> notes.md <<'EOF'\n- avoided ~/.claude/settings.json\nEOF"},"cwd":"` + dir + `"}`)
	r, err := Check(guards.Input{Payload: in, Env: []string{"PATH=" + tools, "HOME=" + dir}, Dir: dir}, filepath.Dir(suite(t).Script))
	if err != nil || !r.Refuse {
		t.Fatalf("%+v, %v; want a refusal", r, err)
	}
	for _, want := range []string{"shfmt", "brew install shfmt", "sudo apt-get install -y shfmt", "sudo pacman -S shfmt"} {
		if !strings.Contains(r.Message, want) {
			t.Errorf("no %q in %q", want, r.Message)
		}
	}
}
