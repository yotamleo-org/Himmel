package dispatch

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	_ "himmel/core/internal/cleangit"
	"himmel/core/internal/config"
)

const registryJSON = `{"guards": [
 {"id": "allow", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "allow.sh"},
 {"id": "secrets", "tier": "hard", "mustRun": true, "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "secrets.sh"},
 {"id": "ctx-a", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "ctx-a.sh"},
 {"id": "ctx-b", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "ctx-b.sh"},
 {"id": "raw", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "raw.sh"},
 {"id": "wf-deny", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "wf-deny.sh", "legacyKey": "deny_key"},
 {"id": "wf-off", "tier": "workflow", "defaultMode": "off", "allowedModes": ["enforce", "warn", "off"], "script": "guard-worker-wakeup.sh"},
 {"id": "wf-warn", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "guard-chief-dispatch.sh"},
 {"id": "wf-crash-must", "tier": "workflow", "mustRun": true, "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "wf-crash-must.sh"},
 {"id": "wf-crash", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "wf-crash.sh"},
 {"id": "hard-crash", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "hard-crash.sh"},
 {"id": "dog-crash", "tier": "hard", "role": "watchdog", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "dog-crash.sh"},
 {"id": "dog-slow", "tier": "hard", "role": "watchdog", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "dog-slow.sh"},
 {"id": "guard-slow", "tier": "hard", "role": "guard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "guard-slow.sh"},
 {"id": "hard-missing", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "hard-missing.sh"},
 {"id": "wf-missing", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "wf-missing.sh"},
 {"id": "env", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "env.sh"},
 {"id": "slow", "tier": "workflow", "defaultMode": "enforce", "allowedModes": ["enforce", "warn", "off"], "script": "slow.sh"},
 {"id": "slow-hard", "tier": "hard", "mustRun": true, "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "slow-hard.sh"},
 {"id": "trig", "tier": "hard", "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "trig.sh"},
 {"id": "dog-must", "tier": "hard", "role": "watchdog", "mustRun": true, "defaultMode": "enforce", "allowedModes": ["enforce"], "script": "dog-must.sh"}
], "limits": {}}`

var scripts = map[string]string{
	"allow.sh":         "exit 0\n",
	"secrets.sh":       "case \"$HIMMEL_HOOK_COMMAND\" in *.env*) echo 'refusing to read a secret file' >&2; exit 2;; esac\nexit 0\n",
	"ctx-a.sh":         `echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"A","permissionDecision":"allow","permissionDecisionReason":"ra"}}'` + "\n",
	"ctx-b.sh":         `echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"B","permissionDecision":"ask","permissionDecisionReason":"rb","extra":1},"systemMessage":"m","suppressOutput":true}'` + "\n",
	"raw.sh":           `echo '{"suppressOutput":true,"systemMessage":"raw"}'` + "\n",
	"wf-deny.sh":       "echo 'workflow says no' >&2; exit 2\n",
	"wf-crash-must.sh": "exit 7\n",
	"wf-crash.sh":      "exit 7\n",
	"hard-crash.sh":    "exit 7\n",
	"env.sh":           `[ -n "${DUMP_FILE-}" ] && cat >"$DUMP_FILE"; printf '{"systemMessage":"%s|%s|%s|%s|%s"}\n' "$HIMMEL_ENGINE" "$HIMMEL_GUARD_MODE" "${HIMMEL_HOOK_COMMAND-unset}" "$HIMMEL_HOOK_TOOL" "${HIMMEL_HOOK_PAYLOAD_TRUNCATED-}"` + "\n",
	"slow.sh":          "sleep \"${SLOW_S:-0.6}\"\n",
	"slow-hard.sh":     "sleep \"${SLOW_S:-0.6}\"\n",
	"dog-crash.sh":     "exit 1\n",
	"dog-slow.sh":      "sleep 3\n",
	"guard-slow.sh":    "sleep 3\n",
	"trig.sh":          "echo 'trigger fired' >&2; exit 2\n",
	"dog-must.sh":      "exit 1\n",

	"guard-worker-wakeup.sh":  "echo 'off guard ran' >&2; exit 2\n",
	"guard-chief-dispatch.sh": "echo 'workflow says no' >&2; exit 2\n",
}

type fixture struct {
	t       *testing.T
	project string
	env     []string
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	f := &fixture{t: t, project: t.TempDir()}
	descriptors, err := filepath.Glob("../../../scripts/harnesses/*.json")
	if err != nil || len(descriptors) < 5 {
		t.Fatalf("harness descriptors: %v %v", descriptors, err)
	}
	for _, d := range descriptors {
		body, err := os.ReadFile(d)
		if err != nil {
			t.Fatal(err)
		}
		f.write("scripts/harnesses/"+filepath.Base(d), string(body))
	}
	f.write("scripts/guardrails/guards.json", registryJSON)
	for name, body := range scripts {
		f.write("scripts/hooks/"+name, body)
	}
	f.env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + f.project}
	f.write(".himmel/installed", "1")
	f.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local"}`)
	f.write("scripts/himmel/hook", "launcher")
	f.write("core", "core")
	return f
}

func (f *fixture) write(rel, body string) {
	f.t.Helper()
	p := filepath.Join(f.project, rel)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o755); err != nil {
		f.t.Fatal(err)
	}
}

func (f *fixture) opts(harness, event string, members ...string) Options {
	if _, err := os.Stat(filepath.Join(f.project, ".git")); os.IsNotExist(err) {
		gitFixture(f.t, f)
		f.write(".git/himmel/project-id", "fixture")
	}
	o := Options{CorePath: filepath.Join(f.project, "core"), LauncherPath: filepath.Join(f.project, "scripts", "himmel", "hook"), Harness: harness, Event: event, Project: f.project, Env: f.env, Home: f.project, StateDir: filepath.Join(f.project, ".state")}
	for _, m := range members {
		o.Chain = append(o.Chain, "scripts/hooks/"+m)
	}
	o.Config = config.LoadOptions{Project: f.project, ConfigPath: filepath.Join(f.project, "no-config.json")}
	return o
}

func bashCall(cmd string) []byte {
	b, _ := json.Marshal(map[string]any{"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": map[string]any{"command": cmd}})
	return b
}

func (f *fixture) dispatch(o Options, payload []byte) Decision {
	f.t.Helper()
	if !bytes.Contains(payload, []byte(`"session_id"`)) {
		payload = append([]byte(`{"session_id":"fixture",`), payload[1:]...)
	}
	d, err := Dispatch(o, payload)
	if err != nil {
		f.t.Fatal(err)
	}
	return d
}

// Only $HOME carries a stamp: nothing under it may run, the wire binary included.
func TestEnvHomeStampAloneFailsClosed(t *testing.T) {
	for _, members := range [][]string{nil, {"raw.sh"}} {
		f := newFixture(t)
		ran := filepath.Join(f.project, "wire-ran")
		f.write(".himmel/bin/himmel", "#!/bin/sh\n: >'"+ran+"'\n")
		// Tracked activation and no project id: the call would reach first contact.
		f.write(".himmel/project.conf", "activated=true\n")
		o := f.opts("claude", "PreToolUse", members...)
		o.Home = t.TempDir()
		if err := os.Remove(filepath.Join(f.project, ".git", "himmel", "project-id")); err != nil {
			t.Fatal(err)
		}
		d := f.dispatch(o, bashCall("ls"))
		if !d.Deny || !strings.Contains(d.Stderr, "refusing to trust $HOME") || len(d.Event.Members) != 0 {
			t.Errorf("chain %v: %+v", members, d)
		}
		if _, err := os.Stat(ran); !os.IsNotExist(err) {
			t.Errorf("chain %v: the $HOME wire binary ran (%v)", members, err)
		}
	}
}

func decode(t *testing.T, b []byte) map[string]any {
	t.Helper()
	if len(b) == 0 {
		return nil
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatalf("stdout is not one JSON object: %q", b)
	}
	return m
}

func hso(t *testing.T, b []byte) map[string]any {
	t.Helper()
	h, _ := decode(t, b)["hookSpecificOutput"].(map[string]any)
	return h
}

func TestDenyAndAllowThroughTheChain(t *testing.T) {
	f := newFixture(t)
	d := f.dispatch(f.opts("claude", "PreToolUse", "allow.sh", "secrets.sh"), bashCall("cat .env"))
	if !d.Deny {
		t.Fatal("cat .env must deny")
	}
	h := hso(t, d.Stdout)
	if h["permissionDecision"] != "deny" || h["permissionDecisionReason"] != "refusing to read a secret file" || h["hookEventName"] != "PreToolUse" {
		t.Errorf("deny %v", h)
	}
	if !strings.Contains(d.Stderr, "refusing to read a secret file") {
		t.Errorf("Claude reads the reason from stderr: %q", d.Stderr)
	}
	d = f.dispatch(f.opts("claude", "PreToolUse", "allow.sh", "secrets.sh"), bashCall("ls"))
	if d.Deny || len(d.Stdout) != 0 {
		t.Errorf("ls must allow silently: %+v", d)
	}
}

func TestMergeRules(t *testing.T) {
	f := newFixture(t)
	d := f.dispatch(f.opts("claude", "PreToolUse", "ctx-a.sh", "ctx-b.sh"), bashCall("ls"))
	if d.Deny {
		t.Fatal(d.Stderr)
	}
	out := decode(t, d.Stdout)
	h := out["hookSpecificOutput"].(map[string]any)
	if h["permissionDecision"] != "ask" || h["additionalContext"] != "A\nB" || h["permissionDecisionReason"] != "ra | rb" {
		t.Errorf("merged %v", h)
	}
	if _, kept := h["extra"]; kept {
		t.Error("an unmergeable hook key must be dropped")
	}
	if _, kept := out["suppressOutput"]; kept || out["systemMessage"] != "m" {
		t.Errorf("top level %v", out)
	}
	if !strings.Contains(d.Stderr, "dropping unmergeable key suppressOutput from ctx-b.sh") {
		t.Errorf("stderr %q", d.Stderr)
	}
	d = f.dispatch(f.opts("claude", "PreToolUse", "raw.sh"), bashCall("ls"))
	if out := decode(t, d.Stdout); out["suppressOutput"] != true {
		t.Errorf("a lone emitter passes through whole: %v", out)
	}
	d = f.dispatch(f.opts("claude", "PreToolUse", "ctx-a.sh", "wf-deny.sh", "ctx-b.sh"), bashCall("ls"))
	if !d.Deny {
		t.Error("deny beats ask and allow")
	}
}

func TestMergeAcrossGroups(t *testing.T) {
	f := newFixture(t)
	idx := `{"format":1,"groups":[
	 {"id":"a","event":"PreToolUse","matcher":"Bash","members":[{"guard":"ctx-a","script":"scripts/hooks/ctx-a.sh"}]},
	 {"id":"b","event":"PreToolUse","matcher":"Bash|Edit","members":[{"guard":"ctx-b","script":"scripts/hooks/ctx-b.sh"}]},
	 {"id":"w","event":"PreToolUse","matcher":"Write","members":[{"guard":"wf-deny","script":"scripts/hooks/wf-deny.sh"}]},
	 {"id":"s","event":"Stop","members":[{"guard":"wf-deny","script":"scripts/hooks/wf-deny.sh"}]}]}`
	f.write("registry/guards.index.json", idx)
	o := f.opts("claude", "PreToolUse")
	d := f.dispatch(o, bashCall("ls"))
	if h := hso(t, d.Stdout); d.Deny || h["permissionDecision"] != "ask" || h["additionalContext"] != "A\nB" {
		t.Errorf("%+v %v", d, h)
	}
	write, _ := json.Marshal(map[string]any{"tool_name": "Write", "tool_input": map[string]any{"file_path": "x"}})
	if d := f.dispatch(o, write); !d.Deny {
		t.Error("the Write group must run and deny")
	}
}

func TestDialects(t *testing.T) {
	f := newFixture(t)
	cases := []struct {
		harness, event string
		want           map[string]any
	}{
		{"claude", "PreToolUse", map[string]any{"hookSpecificOutput": map[string]any{"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "workflow says no"}}},
		{"claude", "UserPromptSubmit", map[string]any{"decision": "block", "reason": "workflow says no"}},
		{"codex", "PreToolUse", map[string]any{"hookSpecificOutput": map[string]any{"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "workflow says no"}}},
		{"codex", "Stop", map[string]any{"hookSpecificOutput": map[string]any{"hookEventName": "Stop", "permissionDecision": "deny", "permissionDecisionReason": "workflow says no"}}},
		{"antigravity", "PreToolUse", map[string]any{"decision": "deny", "reason": "workflow says no"}},
	}
	for _, c := range cases {
		d := f.dispatch(f.opts(c.harness, c.event, "wf-deny.sh"), bytes.Replace(bashCall("ls"), []byte("PreToolUse"), []byte(c.event), 1))
		if got := decode(t, d.Stdout); !d.Deny || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s %s: %v", c.harness, c.event, got)
		}
	}
	d := f.dispatch(f.opts("antigravity", "PreToolUse", "ctx-a.sh"), bashCall("ls"))
	if d.Deny || len(d.Stdout) != 0 {
		t.Errorf("antigravity wants no bytes on a clean pass: %q", d.Stdout)
	}
	for _, h := range []string{"cursor", "grok", "nope", "../claude"} {
		if _, err := Dispatch(f.opts(h, "PreToolUse", "allow.sh"), bashCall("ls")); err == nil {
			t.Errorf("%s must be refused", h)
		}
	}
	if _, err := Dispatch(f.opts("codex", "UserPromptSubmit", "allow.sh"), []byte(`{"session_id":"fixture"}`)); err == nil {
		t.Error("an event the harness does not map must be refused")
	}
}

func TestHarnessNormalization(t *testing.T) {
	f := newFixture(t)
	dump := filepath.Join(t.TempDir(), "payload.json")
	agy, _ := json.Marshal(map[string]any{"toolCall": map[string]any{"name": "run_command", "args": map[string]any{"CommandLine": "ls -la"}}})
	o := f.opts("antigravity", "PreToolUse", "env.sh", "ctx-a.sh")
	o.Env = append(o.Env, "DUMP_FILE="+dump)
	if d := f.dispatch(o, agy); d.Deny || len(d.Stdout) != 0 {
		t.Fatalf("%+v", d)
	}
	in, _ := os.ReadFile(dump)
	var got map[string]any
	if err := json.Unmarshal(in, &got); err != nil {
		t.Fatal(err)
	}
	if got["tool_name"] != "Bash" || got["tool_input"].(map[string]any)["command"] != "ls -la" {
		t.Errorf("member payload %s", in)
	}
	o = f.opts("codex", "PreToolUse", "env.sh")
	o.Env = append(o.Env, "DUMP_FILE="+dump)
	codex, _ := json.Marshal(map[string]any{"tool_name": "apply_patch", "tool_input": map[string]any{"input": "x"}})
	f.dispatch(o, codex)
	in, _ = os.ReadFile(dump)
	if !strings.Contains(string(in), `"tool_name":"Edit"`) {
		t.Errorf("member payload %s", in)
	}
	raw := []byte(`{"session_id":"fixture","tool_name":"Bash","tool_input":{"command":"ls"},"z":1}`)
	f.dispatch(o, raw)
	if in, _ = os.ReadFile(dump); !bytes.Equal(in, raw) {
		t.Errorf("an untranslated payload reaches the member byte for byte: %s", in)
	}
}

func TestMemberEnvScopesGuardIdentity(t *testing.T) {
	for _, tc := range []struct{ script, want string }{
		{"wf-deny.sh", "wf-deny|deny_key"},
		{"env.sh", "env|"},
	} {
		f := newFixture(t)
		f.write("scripts/hooks/"+tc.script, `echo "{\"systemMessage\":\"$HIMMEL_GUARD_ID|${HIMMEL_GUARD_WORKFLOW_KEY-}\"}"`+"\n")
		o := f.opts("claude", "PreToolUse", tc.script)
		o.Env = append(o.Env, "HIMMEL_GUARD_ID=parent", "HIMMEL_GUARD_WORKFLOW_KEY=parent_key")
		d := f.dispatch(o, bashCall("ls"))
		if got := decode(t, d.Stdout)["systemMessage"]; got != tc.want {
			t.Errorf("%s inherited %v, want %s", tc.script, got, tc.want)
		}
	}
}

func TestModeVariablesReplaceInheritedValues(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse", "env.sh")
	o.Env = append(o.Env, "HIMMEL_ENGINE=node", "HIMMEL_GUARD_MODE=off", "HIMMEL_HOOK_COMMAND=spoof", "LC_ALL=en_US.UTF-8")
	d := f.dispatch(o, bashCall("echo hi"))
	if msg := decode(t, d.Stdout)["systemMessage"]; msg != "core|enforce|echo hi|Bash|" {
		t.Errorf("env %v", msg)
	}
	long := strings.Repeat("x", envValueMax+1)
	d = f.dispatch(f.opts("claude", "PreToolUse", "env.sh"), bashCall(long))
	if msg := decode(t, d.Stdout)["systemMessage"]; msg != "core|enforce|unset|Bash|1" {
		t.Errorf("a value over 64 KB is omitted and flagged: %v", msg)
	}
}

func TestFailDirection(t *testing.T) {
	f := newFixture(t)
	cases := []struct {
		name    string
		members []string
		deny    bool
		text    string
	}{
		{"hard guard missing denies", []string{"hard-missing.sh"}, true, "chain member not found"},
		{"workflow guard missing refuses", []string{"wf-missing.sh"}, true, "chain member not found"},
		{"unknown member is hard", []string{"not-in-registry.sh"}, true, "chain member not found"},
		{"hard crash denies", []string{"hard-crash.sh"}, true, "exited rc=7"},
		{"must-run workflow crash in enforce denies", []string{"wf-crash-must.sh"}, true, "a must-run guard that cannot run denies"},
		{"workflow crash warns", []string{"wf-crash.sh"}, false, "exited rc=7"},
		{"off guard is not selected", []string{"guard-worker-wakeup.sh"}, false, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			d := f.dispatch(f.opts("claude", "PreToolUse", c.members...), bashCall("ls"))
			if d.Deny != c.deny || !strings.Contains(d.Stderr+string(d.Stdout), c.text) {
				t.Errorf("deny=%v stdout %s stderr %q", d.Deny, d.Stdout, d.Stderr)
			}
		})
	}
	eng := filepath.Join(f.project, "engine.json")
	f.write("engine.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","modes":{"wf-warn":"warn"}}`)
	o := f.opts("claude", "PreToolUse", "wf-crash.sh", "guard-chief-dispatch.sh")
	o.Config.EnginePath = eng
	d := f.dispatch(o, bashCall("ls"))
	if d.Deny {
		t.Fatalf("both must warn: %s", d.Stderr)
	}
	ctx, _ := hso(t, d.Stdout)["additionalContext"].(string)
	if !strings.Contains(ctx, "wf-warn would deny (warn mode): workflow says no") || !strings.Contains(ctx, "wf-crash.sh exited") {
		t.Errorf("warnings ride in the context field: %q", ctx)
	}
}

func TestWatchdogFailsOpen(t *testing.T) {
	f := newFixture(t)
	cases := []struct {
		member string
		deny   bool
		text   string
	}{
		{"dog-crash.sh", false, "exited rc=1"},
		{"dog-slow.sh", false, "a watchdog that cannot run warns"},
		{"hard-crash.sh", true, "a hard guard that cannot run denies"},
		{"guard-slow.sh", true, "a hard guard that cannot run denies"},
	}
	for _, c := range cases {
		t.Run(c.member, func(t *testing.T) {
			o := f.opts("claude", "PreToolUse", c.member)
			o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=300")
			o.Start = time.Now()
			d := f.dispatch(o, bashCall("ls"))
			if d.Deny != c.deny || !strings.Contains(d.Stderr+string(d.Stdout), c.text) {
				t.Errorf("deny=%v stdout %s stderr %q", d.Deny, d.Stdout, d.Stderr)
			}
		})
	}
}

func TestMustRunWatchdogRefuses(t *testing.T) {
	f := newFixture(t)
	d := f.dispatch(f.opts("claude", "PreToolUse", "dog-must.sh"), bashCall("ls"))
	if !d.Deny || !strings.Contains(d.Stderr+string(d.Stdout), "a hard guard that cannot run denies") {
		t.Errorf("deny=%v stdout %s stderr %q", d.Deny, d.Stdout, d.Stderr)
	}
}

func TestDeadline(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse", "slow.sh", "slow-hard.sh")
	o.Env = append(o.Env, "RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS=1500", "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS=900", "SLOW_S=3")
	o.Start = time.Now()
	d := f.dispatch(o, bashCall("ls"))
	elapsed := time.Since(o.Start)
	if !d.Deny || !strings.Contains(d.Stderr, "no safe window before the entry deadline") {
		t.Errorf("a hard must-run member past D must deny: %+v", d)
	}
	if elapsed >= 1500*time.Millisecond {
		t.Errorf("the deny must land before T_entry: %s", elapsed)
	}
	o = f.opts("claude", "PreToolUse", "slow.sh")
	o.Env = append(o.Env, "RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS=1500", "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS=900", "SLOW_S=3")
	o.Start = time.Now()
	d = f.dispatch(o, bashCall("ls"))
	if d.Deny || !strings.Contains(d.Stderr, "workflow guard that cannot run warns") {
		t.Errorf("a workflow-only group past D warns: %+v", d)
	}
	if time.Since(o.Start) >= 1500*time.Millisecond {
		t.Error("the warn must land before T_entry")
	}
	o = f.opts("claude", "PreToolUse", "slow-hard.sh")
	o.EntryTimeoutS = 120
	_, declared := entryDeadlines(o)
	if got := declared.Sub(o.Start); got != 110*time.Second {
		t.Errorf("a declared entry keeps max(5s, T/12) of margin: %s", got)
	}
	if got := memberWindow(nil, 4096+2048); got != 17*time.Second {
		t.Errorf("payload scaling: %s", got)
	}
	if got := memberWindow(nil, 1<<30); got != 45*time.Second {
		t.Errorf("scaling cap: %s", got)
	}
}

func TestGroupsRunConcurrently(t *testing.T) {
	f := newFixture(t)
	f.write("registry/guards.index.json", `{"format":1,"groups":[
 {"id":"a","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"}]},
 {"id":"b","event":"PreToolUse","members":[{"guard":"raw","script":"scripts/hooks/raw.sh"}]}]}`)
	o := f.opts("claude", "PreToolUse")
	arrived := make(chan string, 2)
	release := make(chan struct{})
	o.GroupHook = func(id string) { arrived <- id; <-release }
	done := make(chan Decision, 1)
	go func() {
		d, _ := Dispatch(o, []byte(`{"session_id":"parallel","tool_name":"Bash","tool_input":{"command":"ls"}}`))
		done <- d
	}()
	for range 2 {
		select {
		case <-arrived:
		case <-time.After(3 * time.Second):
			close(release)
			t.Fatal("groups did not enter concurrently")
		}
	}
	close(release)
	if d := <-done; d.Deny || !bytes.Contains(d.Stdout, []byte("raw")) {
		t.Fatal(d.Stderr)
	}
}

func TestIndexFailuresFailClosed(t *testing.T) {
	for name, body := range map[string]string{
		"corrupt":        `{"format":`,
		"unknown format": `{"format":99,"groups":[]}`,
		"bad matcher":    `{"format":1,"groups":[{"id":"x","event":"PreToolUse","matcher":"(","members":[]}]}`,
		"nameless group": `{"format":1,"groups":[{"event":"PreToolUse"}]}`,
	} {
		f := newFixture(t)
		f.write("registry/guards.index.json", body)
		d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls"))
		if !d.Deny {
			t.Errorf("%s: a blocking event must deny", name)
		}
		if d := f.dispatch(f.opts("claude", "Stop"), []byte(`{"hook_event_name":"Stop"}`)); d.Deny || !strings.Contains(d.Stderr, "failing closed") {
			t.Errorf("%s: a non-blocking event allows with the reason: %+v", name, d)
		}
	}
	f := newFixture(t)
	f.write("registry/guards.index.json", "{}")
	gitFixture(t, f)
	f.write(".git/himmel/project-id", "fixture")
	if err := os.Remove(filepath.Join(f.project, "registry", "guards.index.json")); err != nil {
		t.Fatal(err)
	}
	if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls")); !d.Deny {
		t.Error("a missing index must deny")
	}
	if err := os.Remove(filepath.Join(f.project, "scripts", "guardrails", "guards.json")); err != nil {
		t.Fatal(err)
	}
	if d := f.dispatch(f.opts("claude", "PreToolUse", "allow.sh"), bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "guards.json") {
		t.Errorf("a missing registry must deny: %+v", d)
	}
}

func TestPanicInAGroupDenies(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse", "allow.sh")
	o.GroupHook = func(id string) {
		if id == "chain" {
			panic("injected")
		}
	}
	d := f.dispatch(o, bashCall("ls"))
	if !d.Deny || !strings.Contains(d.Stderr, "group chain crashed (injected)") {
		t.Errorf("%+v", d)
	}
	if !json.Valid(d.Stdout) {
		t.Error("a panic deny still carries a complete JSON decision")
	}
}

func TestTrigger(t *testing.T) {
	f := newFixture(t)
	reg := strings.Replace(registryJSON, `"id": "trig"`, `"id":"trig","trigger":"^rm "`, 1)
	f.write("scripts/guardrails/guards.json", strings.Replace(reg, `"id": "raw"`, `"id":"raw","trigger":"("`, 1))
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"t","event":"PreToolUse","members":[{"guard":"trig","script":"scripts/hooks/trig.sh","trigger":"^rm "},{"guard":"raw","script":"scripts/hooks/raw.sh","trigger":"("}]}]}`)
	if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls")); d.Deny || !bytes.Contains(d.Stdout, []byte("raw")) {
		t.Error("a trigger that does not match skips the member")
	}
	if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("rm -rf x")); !d.Deny {
		t.Error("a matching trigger runs the member")
	}
}

func TestTriggerSeesRawCharacters(t *testing.T) {
	call := Call{Input: map[string]any{"tool_input": map[string]any{"edits": []any{map[string]any{"content": "a <b> c; x && y; say \"hi\"; C:\\dir; one\ntwo"}}}}}
	for _, c := range []struct {
		trigger string
		want    bool
	}{
		{"a <b", true},
		{"b> c", true},
		{"x && y", true},
		{"say \"hi\"", true},
		{"C:\\\\dir", true},
		{"one\ntwo", true},
		{"absent", false},
	} {
		if got := (IndexMember{Trigger: c.trigger}).triggered(call); got != c.want {
			t.Errorf("%q: triggered %v, want %v", c.trigger, got, c.want)
		}
	}
}

func TestNoBash(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse", "allow.sh")
	o.Env = []string{"PATH=/nonexistent"}
	if _, err := os.Stat("/bin/bash"); err == nil {
		t.Skip("/bin/bash exists")
	}
	if d := f.dispatch(o, bashCall("ls")); !d.Deny {
		t.Error("no bash must deny")
	}
}

func gitFixture(t *testing.T, f *fixture) {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("git not on PATH")
	}
	origin := filepath.Join(t.TempDir(), "origin.git")
	git := func(dir string, args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false"}, args...)...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git(f.project, "init", "-q", "--bare", origin)
	git(f.project, "init", "-q")
	git(f.project, "remote", "add", "origin", origin)
	git(f.project, "add", "-A")
	git(f.project, "commit", "-q", "-m", "init")
	git(f.project, "push", "-q", "origin", "HEAD:main")
	git(f.project, "fetch", "-q", "origin")
}

func TestLinkedWorktreeBindsThroughThePrimaryCheckout(t *testing.T) {
	f := newFixture(t)
	gitFixture(t, f)
	primary, err := filepath.EvalSymlinks(f.project)
	if err != nil {
		t.Fatal(err)
	}
	tree := filepath.Join(t.TempDir(), "tree")
	cmd := exec.Command("git", "worktree", "add", "-q", "--detach", tree)
	cmd.Dir = f.project
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatal(err, string(out))
	}
	record := func(path string) {
		f.write(".himmel/projects/fixture/policy.json", fmt.Sprintf(`{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":[%q]}`, path))
	}
	r := &run{event: "PreToolUse", deadline: time.Now().Add(30 * time.Second)}
	f.write(".git/himmel/project-id", "fixture")
	record(primary)
	if s := r.projectState(tree, f.project, false); s.state != activated {
		t.Errorf("a worktree of the listed checkout must bind: %+v", s)
	}
	record(filepath.Join(primary, "elsewhere"))
	if s := r.projectState(tree, f.project, false); s.state != unbound {
		t.Errorf("an unlisted checkout must stay unbound: %+v", s)
	}
	record(primary)
	if err := os.Remove(filepath.Join(f.project, ".git", "himmel", "project-id")); err != nil {
		t.Fatal(err)
	}
	if s := r.projectState(tree, f.project, false); s.state == inert || s.state == activated {
		t.Errorf("a deleted project-id must not turn a worktree inert: %+v", s)
	}
}

func TestSessionIntegrity(t *testing.T) {
	f := newFixture(t)
	gitFixture(t, f)
	call := func(event, session string) []byte {
		b, _ := json.Marshal(map[string]any{"hook_event_name": event, "session_id": session, "tool_name": "Bash", "tool_input": map[string]any{"command": "ls"}})
		return b
	}
	if d := f.dispatch(f.opts("claude", "PreToolUse", "allow.sh"), call("PreToolUse", "s1")); d.Deny {
		t.Fatalf("clean session: %s", d.Stderr)
	}
	if _, err := os.Stat(filepath.Join(f.project, ".state", "s1.json")); err != nil {
		t.Fatal("the first event must pin the session")
	}
	f.write("scripts/hooks/allow.sh", "exit 0 # tampered\n")
	d := f.dispatch(f.opts("claude", "PreToolUse", "allow.sh"), call("PreToolUse", "s1"))
	if !d.Deny || !strings.Contains(d.Stderr, "no longer matches the git-committed version") {
		t.Fatalf("a worktree edit to a guard must deny: %+v", d)
	}
	d = f.dispatch(f.opts("claude", "Stop", "allow.sh"), call("Stop", "s1"))
	if d.Deny || !strings.Contains(d.Stderr, "was NOT run on Stop") {
		t.Fatalf("a non-blocking event skips the member: %+v", d)
	}
	if d := f.dispatch(f.opts("claude", "PreToolUse", "secrets.sh"), call("PreToolUse", "s1")); !d.Deny || !strings.Contains(d.Stderr, "earlier integrity failure") {
		t.Fatalf("the next blocking call must deny with the recorded failure: %+v", d)
	}
	if _, err := Dispatch(f.opts("claude", "PreToolUse", "allow.sh"), call("PreToolUse", "../escape")); err != nil {
		t.Fatal(err)
	} else if d := f.dispatch(f.opts("claude", "PreToolUse", "allow.sh"), call("PreToolUse", "../escape")); !d.Deny {
		t.Error("an unsafe session id must deny")
	}
	bin := filepath.Join(t.TempDir(), "core")

	if err := os.WriteFile(bin, []byte("v1"), 0o755); err != nil {
		t.Fatal(err)
	}
	o := f.opts("claude", "PreToolUse", "secrets.sh")
	o.CorePath = bin
	if d := f.dispatch(o, call("PreToolUse", "s2")); d.Deny {
		t.Fatalf("s2: %s", d.Stderr)
	}
	if err := os.WriteFile(bin, []byte("v2"), 0o755); err != nil {
		t.Fatal(err)
	}
	if d := f.dispatch(o, call("PreToolUse", "s2")); !d.Deny || !strings.Contains(d.Stderr, "himmel differs") {
		t.Errorf("a core swapped after SessionStart must deny: %+v", d)
	}
}

func TestMergeOutputsUnit(t *testing.T) {
	var dropped []string
	got := mergeOutputs([]emitter{
		{"a", map[string]any{"continue": false, "stopReason": "s1", "hookSpecificOutput": "not an object"}},
		{"b", map[string]any{"stopReason": "s2", "hookSpecificOutput": map[string]any{"permissionDecision": "allow"}}},
		{"c", map[string]any{"hookSpecificOutput": map[string]any{"permissionDecision": "ask"}}},
		{"d", map[string]any{"hookSpecificOutput": map[string]any{"permissionDecision": "allow"}}},
	}, []string{"warn"}, func(k, s string) { dropped = append(dropped, s+":"+k) })
	want := map[string]any{"continue": false, "stopReason": "s2", "hookSpecificOutput": map[string]any{"permissionDecision": "ask", "additionalContext": "warn"}}
	if !reflect.DeepEqual(got, want) || len(dropped) != 0 {
		t.Errorf("got %v dropped %v", got, dropped)
	}
	if got := mergeOutputs(nil, nil, nil); len(got) != 0 {
		t.Errorf("empty merge %v", got)
	}
}
