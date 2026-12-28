package cli

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const optInRegistry = `{"guards":[
 {"id":"wf","tier":"workflow","defaultMode":"off","allowedModes":["enforce","warn","off"],"script":"block-subagent-park.sh","legacyKey":"wf_key"},
 {"id":"on","tier":"workflow","defaultMode":"enforce","allowedModes":["enforce","warn","off"],"script":"on.sh","legacyKey":"on_key"}],"limits":{}}`

func TestSettingsFolderOptIn(t *testing.T) {
	dir := project(t)
	write := func(path, body string) string {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		return filepath.Dir(path)
	}
	link := func(from, to string) {
		t.Helper()
		if err := os.Symlink(from, to); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(dir, "scripts", "guardrails", "guards.json"), optInRegistry)
	write(filepath.Join(dir, "scripts", "hooks", "block-subagent-park.sh"), "echo 'opted in' >&2; exit 2\n")
	cmd := exec.Command("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "opt-in")
	cmd.Dir = dir
	add := exec.Command("git", "add", "scripts")
	add.Dir = dir
	if out, err := add.CombinedOutput(); err != nil {
		t.Fatal(err, string(out))
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatal(err, string(out))
	}

	root := t.TempDir()
	folder := func(name, body string) string { return write(filepath.Join(root, name, "config.json"), body) }
	on := folder("on", `{"policy":{"workflowGuards":{"wf_key":true}}}`)
	link(on, filepath.Join(root, "linked-dir"))
	if err := os.Mkdir(filepath.Join(root, "linked-file"), 0o700); err != nil {
		t.Fatal(err)
	}
	link(filepath.Join(on, "config.json"), filepath.Join(root, "linked-file", "config.json"))
	none := filepath.Join(root, "none.json")
	operatorOff := filepath.Join(folder("operator", `{"policy":{"workflowGuards":{"wf_key":false}}}`), "config.json")
	operatorWarn := filepath.Join(folder("warn", `{"policy":{"guards":{"wf":"warn"}}}`), "config.json")

	for _, c := range []struct{ name, folder, config, guard, want string }{
		{"opt-in", on, none, "wf", "enforce"},
		{"no folder", "", none, "wf", "off"},
		{"missing folder", filepath.Join(root, "absent"), none, "wf", "off"},
		{"linked folder", filepath.Join(root, "linked-dir"), none, "wf", "off"},
		{"linked file", filepath.Join(root, "linked-file"), none, "wf", "off"},
		{"malformed file", folder("bad", "{"), none, "wf", "off"},
		{"not a boolean", folder("text", `{"policy":{"workflowGuards":{"wf_key":"true"}}}`), none, "wf", "off"},
		{"lowers nothing", folder("low", `{"policy":{"workflowGuards":{"on_key":false},"guards":{"on":"off"}}}`), none, "on", "enforce"},
		{"the operator's false stands", on, operatorOff, "wf", "off"},
		{"the operator's mode stands", on, operatorWarn, "wf", "warn"},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Setenv("HIMMEL_CONFIG_DIR", c.folder)
			var out bytes.Buffer
			if err := RunConfig([]string{"resolve", "--project", dir, "--config", c.config, "--guard", c.guard}, &out); err != nil || strings.TrimSpace(out.String()) != c.want {
				t.Errorf("got %q %v, want %s", out.String(), err, c.want)
			}
		})
	}

	for folder, want := range map[string]int{on: ExitDeny, "": 0} {
		var out, stderr bytes.Buffer
		home := t.TempDir()
		env := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "HIMMEL_CONFIG_DIR=" + folder}
		payload := `{"session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"}}`
		rc := RunHook([]string{"--harness", "claude", "--event", "PreToolUse", "--project", dir, "--chain", "scripts/hooks/block-subagent-park.sh"},
			HookIO{LoginHome: home, Stdin: strings.NewReader(payload), Stdout: &out, Stderr: &stderr, Env: env, Start: time.Now()})
		if rc != want || strings.Contains(stderr.String(), "opted in") != (want == ExitDeny) {
			t.Errorf("hook with folder %q: rc %d stderr %q", folder, rc, stderr.String())
		}
	}
}
