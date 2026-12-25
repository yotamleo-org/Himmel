package cli

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func project(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	write := func(rel, body string) {
		p := filepath.Join(dir, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, h := range []string{"claude", "codex", "antigravity", "cursor", "grok"} {
		body, err := os.ReadFile(filepath.Join("..", "..", "..", "scripts", "harnesses", h+".json"))
		if err != nil {
			t.Fatal(err)
		}
		write("scripts/harnesses/"+h+".json", string(body))
	}
	write("scripts/guardrails/guards.json", `{"guards":[
	 {"id":"secrets","tier":"hard","mustRun":true,"defaultMode":"enforce","allowedModes":["enforce"],"script":"secrets.sh"},
	 {"id":"wf","tier":"workflow","defaultMode":"enforce","allowedModes":["enforce","warn","off"],"script":"wf.sh","legacyKey":"wf_key"}],
	 "limits":{"fleetCap":{"type":"integer","default":4}}}`)
	write("scripts/hooks/secrets.sh", "case \"$HIMMEL_HOOK_COMMAND\" in *.env*) echo 'secret file' >&2; exit 2;; esac\n")
	write("scripts/hooks/wf.sh", "exit 0\n")
	write("scripts/himmel/hook", "launcher")
	for _, args := range [][]string{{"init", "-q"}, {"add", "scripts"}, {"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "fixture"}} {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
	}
	return dir
}

func hook(t *testing.T, dir, payload string, args ...string) (int, string, string) {
	t.Helper()
	var out, errOut bytes.Buffer
	home := t.TempDir()
	env := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "CLAUDE_PROJECT_DIR=" + dir}
	rc := RunHook(args, HookIO{LoginHome: home, Stdin: strings.NewReader(payload), Stdout: &out, Stderr: &errOut, Env: env, Start: time.Now()})
	return rc, out.String(), errOut.String()
}

func TestHookExitContract(t *testing.T) {
	dir := project(t)
	call := func(cmd string) string {
		b, _ := json.Marshal(map[string]any{"session_id": "s", "tool_name": "Bash", "tool_input": map[string]any{"command": cmd}})
		return string(b)
	}
	base := []string{"--harness", "claude", "--event", "PreToolUse", "--registry", filepath.Join(dir, "scripts", "guardrails", "guards.json"), "--config", filepath.Join(dir, "none.json"), "--chain"}
	rc, out, errOut := hook(t, dir, call("cat .env"), append(base, "scripts/hooks/secrets.sh")...)
	if rc != exitBlock || !json.Valid([]byte(out)) || !strings.Contains(errOut, "secret file") {
		t.Fatalf("deny: rc %d out %q err %q", rc, out, errOut)
	}
	rc, out, _ = hook(t, dir, call("ls"), append(base, "scripts/hooks/secrets.sh")...)
	if rc != 0 || out != "" {
		t.Fatalf("allow: rc %d out %q", rc, out)
	}
	rc, _, _ = hook(t, dir, call("ls"), "--harness", "cursor", "--event", "PreToolUse", "--chain", "scripts/hooks/secrets.sh")
	if rc != exitUsage {
		t.Errorf("cursor must be refused with a non-42 status: %d", rc)
	}
}

func TestHookLoginHomeIgnoresEnv(t *testing.T) {
	account, err := user.Current()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", t.TempDir())
	// An explicit project resolves the login home without probing its installation.
	o, err := parseHook([]string{"--harness", "claude", "--event", "Stop", "--project", "/p"}, os.Environ(), "")
	if err != nil || o.Home != account.HomeDir {
		t.Fatalf("login home = %q, want %q (err=%v)", o.Home, account.HomeDir, err)
	}
}

func TestHookLoginHomeWins(t *testing.T) {
	home, spoof := t.TempDir(), t.TempDir()
	base := filepath.Join(home, ".himmel")
	active := filepath.Join(base, "runtime", "active")
	if err := os.MkdirAll(filepath.Dir(active), 0o700); err != nil {
		t.Fatal(err)
	}
	program := filepath.Join(t.TempDir(), "himmel")
	if err := os.WriteFile(program, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(program, active); err != nil {
		t.Fatal(err)
	}
	runtime, err := filepath.EvalSymlinks(filepath.Dir(program))
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(spoof, ".himmel"), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{home, spoof} {
		if err := os.WriteFile(filepath.Join(dir, ".himmel", "installed"), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", spoof)
	o, err := parseHook([]string{"--harness", "claude", "--event", "PreToolUse"}, []string{"HOME=" + spoof, "CLAUDE_PROJECT_DIR=/p"}, home)
	if err != nil || o.Home != home || o.Project != runtime || o.Config.Project != "/p" ||
		o.Config.ConfigPath != filepath.Join(base, "config.json") || o.StateDir != filepath.Join(base, "state", "integrity") {
		t.Fatalf("spoofed HOME displaced the login home: %+v %v", o, err)
	}
}

func TestHookEnvHomeStampSelectsNothing(t *testing.T) {
	home, spoof := t.TempDir(), t.TempDir()
	if err := os.MkdirAll(filepath.Join(spoof, ".himmel", "runtime", "active"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(spoof, ".himmel", "installed"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	o, err := parseHook([]string{"--harness", "claude", "--event", "PreToolUse"}, []string{"HOME=" + spoof, "CLAUDE_PROJECT_DIR=/p"}, home)
	if err != nil || o.Project != "/p" || o.ReleaseHome != "" || o.LauncherPath != "/p/scripts/himmel/hook" ||
		o.StateDir != filepath.Join(home, ".himmel", "state", "integrity") {
		t.Fatalf("$HOME selected part of the runtime: %+v %v", o, err)
	}
}

func TestHookFlags(t *testing.T) {
	dir := project(t)
	bad := [][]string{
		{"--harness", "claude", "--event", "PreToolUse", "--entry-timeout-s=120", "--chain", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=120", "--entry-timeout-s=121", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=120", "--chain", "--entry-timeout-s=121", "x.sh"},
		{},
		{"--harness", "claude"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain"},
		{"--harness", "claude", "--event", "PreToolUse", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--entry-timeout-s=120"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=60", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=601", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=090", "x.sh"},
		{"--harness", "claude", "--event", "PreToolUse", "--chain", "--index", "i.json", "x.sh"},
		{"--bogus"},
	}
	for _, args := range bad {
		if rc, _, errOut := hook(t, dir, "{}", args...); rc != exitUsage || !strings.Contains(errOut, "usage:") {
			t.Errorf("%v: rc %d err %q", args, rc, errOut)
		}
	}
	o, err := parseHook([]string{"--harness", "claude", "--event", "PreToolUse", "--chain", "--entry-timeout-s=120", "a.sh"}, []string{"CLAUDE_PROJECT_DIR=/p"}, t.TempDir())
	if err != nil || o.EntryTimeoutS != 120 || o.Project != "/p" || o.Config.Project != "/p" || len(o.Chain) != 1 {
		t.Errorf("%+v %v", o, err)
	}
	if o, err := parseHook([]string{"--harness", "claude", "--event", "Stop"}, nil, t.TempDir()); err != nil || o.Project == "" {
		t.Errorf("the project falls back to the working directory: %+v %v", o, err)
	}
}

type failWriter struct{}

func (failWriter) Write([]byte) (int, error) { return 0, os.ErrClosed }

func TestHookWriteFailureIsACrash(t *testing.T) {
	home := t.TempDir()
	dir := project(t)
	payload := `{"tool_name":"Bash","tool_input":{"command":"cat .env"}}`
	rc := RunHook([]string{"--harness", "claude", "--event", "PreToolUse", "--project", dir, "--config", filepath.Join(dir, "none.json"), "--chain", "scripts/hooks/secrets.sh"},
		HookIO{LoginHome: home, Stdin: strings.NewReader(payload), Stdout: failWriter{}, Stderr: &bytes.Buffer{}, Env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + home}, Start: time.Now()})
	if rc == ExitDeny || rc == 0 {
		t.Errorf("a deny that could not be written must not exit 42 or 0: %d", rc)
	}
}

func TestConfigResolve(t *testing.T) {
	dir := project(t)
	args := []string{"resolve", "--project", dir, "--config", filepath.Join(dir, "none.json")}
	var out bytes.Buffer
	if err := RunConfig(append(args, "--guard", "wf", "--json"), &out); err != nil || strings.TrimSpace(out.String()) != `{"value":"enforce","layer":"registry-default"}` {
		t.Errorf("%q %v", out.String(), err)
	}
	out.Reset()
	if err := RunConfig(append(args, "--guard", "secrets"), &out); err != nil || out.String() != "enforce\n" {
		t.Errorf("%q %v", out.String(), err)
	}
	out.Reset()
	if err := RunConfig(append(args, "--limit", "fleetCap"), &out); err != nil || out.String() != "4\n" {
		t.Errorf("%q %v", out.String(), err)
	}
	out.Reset()
	if err := RunConfig(append(args, "--limit", "fleetCap", "--json"), &out); err != nil || strings.TrimSpace(out.String()) != `{"value":4,"layer":"registry-default"}` {
		t.Errorf("%q %v", out.String(), err)
	}
	out.Reset()
	if err := RunConfig(args, &out); err != nil {
		t.Fatal(err)
	}
	var all map[string]any
	if err := json.Unmarshal(out.Bytes(), &all); err != nil || all["guards"] == nil || all["limits"] == nil {
		t.Errorf("%s %v", out.String(), err)
	}
	for _, bad := range [][]string{nil, {"explain"}, append(args, "--limit", "nope"), append(args, "extra"), append(args, "--guard", "a", "--limit", "b"), {"resolve", "--nope"}, {"resolve", "--project", filepath.Join(dir, "missing")}} {
		if err := RunConfig(bad, &bytes.Buffer{}); err == nil {
			t.Errorf("%v must fail", bad)
		}
	}
}

func TestReleaseRuntimeUnderSymlinkedHome(t *testing.T) {
	root := t.TempDir()
	real := filepath.Join(root, "real")
	release := filepath.Join(real, ".himmel", "runtime", "store", "v1")
	if err := os.MkdirAll(release, 0o700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(root, "link")
	program := filepath.Join(release, "himmel")
	if err := os.WriteFile(program, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, pair := range [][2]string{{program, filepath.Join(real, ".himmel", "runtime", "active")}, {real, link}} {
		if err := os.Symlink(pair[0], pair[1]); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(real, ".himmel", "installed"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	o, err := parseHook([]string{"--harness", "claude", "--event", "PreToolUse"}, nil, link)
	if err != nil || o.ReleaseHome == "" {
		t.Fatalf("release home %q err %v", o.ReleaseHome, err)
	}
}

func TestTelemetryDBMatchesTheNodeReader(t *testing.T) {
	got := telemetryDB(filepath.Join("home", ".himmel", "state", "integrity"))
	if want := filepath.Join("home", ".himmel", "state", "telemetry", "himmel-telemetry.db"); got != want {
		t.Errorf("got %s, scripts/telemetry/read.mjs reads %s", got, want)
	}
}
