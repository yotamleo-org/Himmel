package cli

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestFailedToolEventAnswersAsTheRunner(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("needs node on PATH")
	}
	dir := project(t)
	runner, err := filepath.Abs(filepath.Join("..", "..", "..", "scripts", "hooks", "run-hook-with-bash.js"))
	if err != nil {
		t.Fatal(err)
	}
	for command, refused := range map[string]bool{"ls": false, "cat .env": true} {
		payload := `{"session_id":"s","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"` + command + `"},"error":"Exit code 1","is_interrupt":false}`
		script := filepath.Join(dir, "scripts", "hooks", "secrets.sh")
		node := exec.Command("node", runner, script)
		node.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + t.TempDir(), "HIMMEL_HOOK_COMMAND=" + command}
		node.Stdin = strings.NewReader(payload)
		var text strings.Builder
		node.Stderr = &text
		var exit *exec.ExitError
		if err := node.Run(); err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 2) || (err != nil) != refused {
			t.Fatalf("runner: %q: %v %s", command, err, text.String())
		}
		rc, _, errOut := hook(t, dir, payload, "--harness", "claude", "--event", "PostToolUseFailure", "--config", filepath.Join(dir, "none.json"), "--chain", "scripts/hooks/secrets.sh")
		if (rc == ExitDeny) != refused || rc != 0 && rc != ExitDeny || strings.TrimSpace(errOut) != strings.TrimSpace(text.String()) {
			t.Errorf("%q: exit %d stderr %q, the runner says %q", command, rc, errOut, text.String())
		}
	}
}
