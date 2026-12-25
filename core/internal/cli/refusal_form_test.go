package cli

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRefusalReachesEachHarnessInItsForm(t *testing.T) {
	dir := project(t)
	for _, c := range []struct {
		harness, event, command string
		want                    int
	}{
		{"claude", "PreToolUse", "cat .env", 2},
		{"claude", "PermissionRequest", "cat .env", 2},
		{"claude", "UserPromptSubmit", "cat .env", 2},
		{"claude", "Stop", "cat .env", 2},
		{"codex", "PreToolUse", "cat .env", 42},
		{"codex", "Stop", "cat .env", 42},
		{"antigravity", "PreToolUse", "cat .env", 42},
		{"claude", "PreToolUse", "ls", 0},
		{"claude", "Stop", "ls", 0},
	} {
		payload := fmt.Sprintf(`{"session_id":"s","tool_name":"Bash","tool_input":{"command":%q}}`, c.command)
		rc, out, errOut := hook(t, dir, payload, "--harness", c.harness, "--event", c.event, "--config", filepath.Join(dir, "none.json"), "--chain", "scripts/hooks/secrets.sh")
		if rc != c.want {
			t.Errorf("%s %s %q: exit %d, want %d (stderr %q)", c.harness, c.event, c.command, rc, c.want, errOut)
		}
		if c.want != 0 && (!strings.Contains(errOut, "secret file") || !json.Valid([]byte(out))) {
			t.Errorf("%s %s: the reason belongs on stderr, the decision on stdout: %q %q", c.harness, c.event, errOut, out)
		}
	}
}

type failReader struct{}

func (failReader) Read([]byte) (int, error) { return 0, os.ErrClosed }

func TestFaultOnABlockingEventIsARefusal(t *testing.T) {
	dir := project(t)
	for _, c := range []struct {
		harness, event, command string
		unreadable              bool
		want                    int
		text                    string
	}{
		{"claude", "PreToolUse", "ls", true, 2, "reading the payload"},
		{"claude", "PostToolUse", "ls", true, exitCrash, "reading the payload"},
		{"codex", "PreToolUse", "ls", true, exitCrash, "reading the payload"},
		{"claude", "PreToolUse", "cat .env", false, 2, "secret file"},
		{"claude", "Stop", "cat .env", false, 2, "secret file"},
		{"codex", "PreToolUse", "cat .env", false, exitCrash, "secret file"},
	} {
		var errOut strings.Builder
		home := t.TempDir()
		hio := HookIO{LoginHome: home, Stdout: failWriter{}, Stderr: &errOut, Env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "CLAUDE_PROJECT_DIR=" + dir}, Start: time.Now()}
		hio.Stdin = strings.NewReader(fmt.Sprintf(`{"session_id":"s","tool_name":"Bash","tool_input":{"command":%q}}`, c.command))
		if c.unreadable {
			hio.Stdin = failReader{}
		}
		rc := RunHook([]string{"--harness", c.harness, "--event", c.event, "--config", filepath.Join(dir, "none.json"), "--chain", "scripts/hooks/secrets.sh"}, hio)
		if rc != c.want || !strings.Contains(errOut.String(), c.text) {
			t.Errorf("%s %s unreadable=%v: exit %d, want %d (stderr %q)", c.harness, c.event, c.unreadable, rc, c.want, errOut.String())
		}
	}
}
