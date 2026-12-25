package cli

import (
	"bytes"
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
		{"claude", "PreToolUse", "cat .env", 42},
		{"claude", "PermissionRequest", "cat .env", 42},
		{"claude", "UserPromptSubmit", "cat .env", 42},
		{"claude", "Stop", "cat .env", 42},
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
		{"claude", "PreToolUse", "ls", true, 42, "reading the payload"},
		{"claude", "PostToolUse", "ls", true, exitCrash, "reading the payload"},
		{"codex", "PreToolUse", "ls", true, exitCrash, "reading the payload"},
		{"claude", "PreToolUse", "cat .env", false, exitCrash, "secret file"},
		{"claude", "Stop", "cat .env", false, exitCrash, "secret file"},
		{"codex", "PreToolUse", "cat .env", false, exitCrash, "secret file"},
	} {
		var errOut strings.Builder
		home := t.TempDir()
		var out bytes.Buffer
		hio := HookIO{LoginHome: home, Stdout: failWriter{}, Stderr: &errOut, Env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "CLAUDE_PROJECT_DIR=" + dir}, Start: time.Now()}
		hio.Stdin = strings.NewReader(fmt.Sprintf(`{"session_id":"s","tool_name":"Bash","tool_input":{"command":%q}}`, c.command))
		if c.unreadable {
			hio.Stdin = failReader{}
			hio.Stdout = &out
		}
		rc := RunHook([]string{"--harness", c.harness, "--event", c.event, "--config", filepath.Join(dir, "none.json"), "--chain", "scripts/hooks/secrets.sh"}, hio)
		if rc != c.want || !strings.Contains(errOut.String(), c.text) {
			t.Errorf("%s %s unreadable=%v: exit %d, want %d (stderr %q)", c.harness, c.event, c.unreadable, rc, c.want, errOut.String())
		}
		if c.unreadable && json.Valid(out.Bytes()) != (c.want == 42) {
			t.Errorf("%s %s: a refusal carries one whole object and a crash none: %q", c.harness, c.event, out.String())
		}
	}
}
