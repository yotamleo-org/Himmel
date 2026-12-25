package cli

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Exercise the two-flag entry point in a private installation. A clean
// no-match and a successful child distinguish routing from blanket refusal.
func TestBinaryAudit(t *testing.T) {
	bin := os.Getenv("HIMMEL_CORE_BIN")
	if bin == "" {
		bin = filepath.Join(t.TempDir(), "himmel")
		if out, err := exec.Command("go", "test", "-c", "-o", bin, "../../cmd/himmel").CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
	} else if err := exec.Command(bin, "-test.list", "^$").Run(); err != nil {
		t.Fatalf("HIMMEL_CORE_BIN must be a test build of cmd/himmel; a release build would use the real login home: %v", err)
	}
	root := project(t)
	home := t.TempDir()
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	remove := func(path string) {
		t.Helper()
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
	}
	install := filepath.Join(home, ".himmel")
	launcher := filepath.Join(install, "bin", "himmel-hook")
	write(launcher, "launcher")
	write(filepath.Join(install, "installed"), "ok")
	if err := os.MkdirAll(filepath.Join(install, "runtime"), 0o700); err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(root, "himmel"), "program")
	if err := os.Symlink(filepath.Join(root, "himmel"), filepath.Join(install, "runtime", "active")); err != nil {
		t.Fatal(err)
	}
	id := filepath.Join(root, ".git", "himmel", "project-id")
	write(id, "test")
	policy := filepath.Join(install, "projects", "test", "policy.json")
	rec := fmt.Sprintf(`{"schema":1,"id":"test","paths":[%q],"scope":"project-local","activated":true}`, root)
	write(policy, rec)
	index := filepath.Join(root, "registry", "guards.index.json")
	reg := filepath.Join(root, "scripts", "guardrails", "guards.json")
	write(reg, `{"guards":[
 {"id":"missing","tier":"hard","script":"missing.sh","defaultMode":"enforce","allowedModes":["enforce"]},
 {"id":"slow","tier":"hard","script":"slow.sh","defaultMode":"enforce","allowedModes":["enforce"]},
 {"id":"env","tier":"hard","script":"env.sh","defaultMode":"enforce","allowedModes":["enforce"]},
 {"id":"wf","tier":"workflow","mustRun":true,"script":"absent.sh","defaultMode":"enforce","allowedModes":["enforce","warn","off"]}]}`)
	write(filepath.Join(root, "scripts", "hooks", "slow.sh"), `case "$HIMMEL_HOOK_COMMAND" in
 sleep) sleep 5;;
 flood) head -c 9000000 /dev/zero & head -c 9000000 /dev/zero >&2; wait;;
 *) echo started > "$HOME/started";;
 esac`)
	write(filepath.Join(root, "scripts", "hooks", "env.sh"), `[ -z "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK+x}" ] || exit 2
 echo "$HIMMEL_HOOK_TOOL" >&2; cat >"$HOME/input"`)
	group := func(matcher, guard, script string) string {
		return fmt.Sprintf(`{"format":1,"groups":[{"id":"test","event":"PreToolUse","matcher":%q,"members":[{"guard":%q,"script":%q}]}]}`, matcher, guard, script)
	}
	save := func(body string) {
		t.Helper()
		write(index, body)
		cmd := exec.Command("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "fixture", "--allow-empty")
		cmd.Dir = root
		add := exec.Command("git", "add", "registry", "scripts")
		add.Dir = root
		if out, err := add.CombinedOutput(); err != nil {
			t.Fatal(err, string(out))
		}
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatal(err, string(out))
		}
	}
	sid := 0
	next := func() { sid++ }
	payload := func(tool, command string) string {
		return fmt.Sprintf(`{"session_id":"s%d","cwd":%q,"tool_name":%q,"tool_input":{"command":%q}}`, sid, root, tool, command)
	}
	check := func(label, harness, event, input string, want int, reason string, extra ...string) {
		t.Helper()
		cmd := exec.Command(bin, "hook", "--harness", harness, "--event", event)
		cmd.Dir = root
		cmd.Env = append([]string{"PATH=" + os.Getenv("PATH"), "HOME=" + home, "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1", "TMPDIR=" + t.TempDir()}, extra...)
		cmd.Stdin = strings.NewReader(input)
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr
		var exit *exec.ExitError
		rc := 0
		if err := cmd.Run(); err != nil {
			if !errors.As(err, &exit) {
				t.Fatal(err)
			}
			rc = exit.ExitCode()
		}
		var doc map[string]any
		denied := want == 42
		if denied {
			want = denyStatus(harness)
		}
		if rc != want || !strings.Contains(stderr.String(), reason) || denied && (json.Unmarshal(stdout.Bytes(), &doc) != nil || doc == nil) || !denied && stdout.Len() != 0 {
			t.Errorf("%s: rc=%d stdout=%.200s stderr=%.400s", label, rc, stdout.String(), stderr.String())
			return
		}
		t.Logf("%s rc=%d", label, rc)
	}
	const pre = "PreToolUse"
	check("unmapped malformed", "claude", "BeforeTool", "not json", 2, "does not map")
	check("malformed notification", "claude", "Stop", "not json", 0, "invalid hook payload")
	for _, h := range []string{"claude", "codex", "antigravity", "cursor", "grok"} {
		rc := 42
		if h == "cursor" || h == "grok" {
			rc = 2
		}
		check("sessionless "+h, h, pre, `{"tool_name":"Bash","tool_input":{"command":"ls"}}`, rc, "", "PATH=/absent")
	}
	for _, raw := range []string{"{", "null", "[]", "{}", `{"session_id":1}`, `{"session_id":"a","conversationId":"b"}`, `{"session_id":"bad","tool_name":true}`, `{"session_id":"bad","hook_event_name":"Stop"}`} {
		check("malformed "+raw, "claude", pre, raw, 42, "")
	}
	save(group("Bash", "missing", "scripts/hooks/missing.sh"))
	check("valid Bash witness", "claude", pre, payload("Bash", "ls"), 42, "chain member not found")
	for _, raw := range []string{`{"session_id":"bad","tool_name":"Bash","tool_input":null}`, `{"session_id":"bad","tool_name":"Bash","tool_input":{"command":42}}`, `{"session_id":"bad","tool_name":"Bash","toolCall":{"name":"Edit","args":{}}}`} {
		check("broken tool envelope", "claude", pre, raw, 42, "malformed")
	}
	for _, invalid := range []string{`{"format":1}`, `{"format":1,"groups":[{"event":"PreToolUse","id":"a"}]}`, group("(", "missing", "scripts/hooks/missing.sh"), group("Bash", "missing", "/tmp/missing.sh"), group("Bash", "missing", "../missing.sh")} {
		next()
		save(invalid)
		check("bad index", "claude", pre, payload("Bash", "ls"), 42, "guard index")
	}
	for _, row := range [][3]string{{"codex", "apply_patch", "Edit"}, {"antigravity", "run_command", "Bash"}} {
		h, raw, canonical := row[0], row[1], row[2]
		next()
		save(group(raw, "missing", "scripts/hooks/missing.sh"))
		check("raw match "+h, h, pre, payload(raw, "ls"), 42, "chain member not found")
		next()
		save(group(canonical, "missing", "scripts/hooks/missing.sh"))
		check("canonical no-match "+h, h, pre, payload(raw, "ls"), 0, "")
		next()
		save(group(raw, "env", "scripts/hooks/env.sh"))
		check("canonical child "+h, h, pre, payload(raw, "ls"), 0, canonical)
		body, err := os.ReadFile(filepath.Join(home, "input"))
		if err != nil || !bytes.Contains(body, []byte(`"tool_name":"`+canonical+`"`)) {
			t.Fatal(err, string(body))
		}
	}
	next()
	save(group("Bash", "missing", "scripts/hooks/env.sh"))
	check("wrong script", "claude", pre, payload("Bash", "ls"), 42, "binds guard")
	next()
	save(group("Bash", "wf", "scripts/hooks/absent.sh"))
	check("missing workflow", "claude", pre, payload("Bash", "ls"), 42, "chain member not found")
	next()
	clean := group("Bash", "slow", "scripts/hooks/slow.sh")
	save(clean)
	check("hard timeout", "claude", pre, payload("Bash", "sleep"), 42, "ETIMEDOUT", "RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS=4500", "RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS=1000")
	check("hard overflow", "claude", pre, payload("Bash", "flood"), 42, "ENOBUFS")
	check("expired", "claude", pre, payload("Bash", "marker"), 42, "", "RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS=1")
	if _, err := os.Stat(filepath.Join(home, "started")); !os.IsNotExist(err) {
		t.Fatal("expired call spawned")
	}
	write(index, group("Edit", "slow", "scripts/hooks/slow.sh"))
	check("tampered selection", "claude", pre, payload("Bash", "marker"), 42, "guards.index.json")
	check("Stop records", "claude", "Stop", payload("Bash", "ls"), 0, "recorded")
	write(index, clean)
	check("pending failure", "claude", pre, payload("Bash", "ls"), 42, "earlier integrity failure")
	next()
	check("clean", "claude", pre, payload("Edit", "ls"), 0, "")
	remove(filepath.Join(install, "state", "integrity", fmt.Sprintf("s%d.json", sid)))
	check("deleted record", "claude", pre, payload("Edit", "ls"), 42, "lost")
	next()
	check("new session", "claude", pre, payload("Edit", "ls"), 0, "")
	write(launcher, "replacement")
	check("replaced launcher", "claude", pre, payload("Edit", "ls"), 42, "launcher differs")
	write(launcher, "launcher")
	remove(id)
	check("deleted id", "claude", pre, payload("Edit", "ls"), 42, "record is missing")
	write(id, "test")
	remove(policy)
	check("orphan", "claude", pre, payload("Edit", "ls"), 42, "record is missing")
	write(policy, rec)
	remove(launcher)
	next()
	check("absent launcher", "claude", pre, payload("Bash", "ls"), 42, "could not pin")
	write(launcher, "launcher")
	check("unavailable git", "claude", pre, payload("Bash", "ls"), 42, "could not pin", "PATH=/absent")
	remove(index)
	check("missing index", "claude", pre, payload("Bash", "ls"), 42, "guards.index.json")
	write(index, clean)
	remove(reg)
	for _, h := range []string{"claude", "codex", "antigravity"} {
		check("missing registry "+h, h, pre, payload("Bash", "ls"), 42, "guards.json")
	}

	next()
	active := filepath.Join(install, "runtime", "active")
	remove(active)
	release := filepath.Join(install, "runtime", "store", "v1")
	write(filepath.Join(release, "himmel"), "program")
	files := map[string]string{}
	publish := func(base, rel, body string) {
		write(filepath.Join(base, rel), body)
		files[rel] = fmt.Sprintf("%x", sha256.Sum256([]byte(body)))
	}
	desc, err := os.ReadFile(filepath.Join(root, "scripts", "harnesses", "claude.json"))
	if err != nil {
		t.Fatal(err)
	}
	publish(release, "scripts/harnesses/claude.json", string(desc))
	publish(release, "scripts/guardrails/guards.json", `{"guards":[{"id":"wf","tier":"workflow","defaultMode":"off","allowedModes":["off","warn","enforce"],"script":"block-subagent-park.sh"}]}`)
	publish(release, "scripts/hooks/block-subagent-park.sh", `echo "release witness $CLAUDE_PROJECT_DIR|$HIMMEL_HOOK_CWD" >&2; exit 2`)
	publish(install, "projects/test/index.json", group("Bash", "wf", "scripts/hooks/block-subagent-park.sh"))
	publish(release, "registry/guards.index.json", group("Bash", "wf", "scripts/hooks/block-subagent-park.sh"))
	manifest, err := json.Marshal(map[string]any{"files": files})
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(release, "manifest.json"), string(manifest))
	if err := os.Symlink(filepath.Join(release, "himmel"), active); err != nil {
		t.Fatal(err)
	}
	check("adopter default off", "claude", pre, payload("Bash", "ls"), 0, "")
	write(filepath.Join(root, ".himmel", "project.conf"), "policy.guards.wf=enforce\n")
	check("adopter overlay raise", "claude", pre, payload("Bash", "ls"), 42, "release witness")
	other := project(t)
	sub := filepath.Join(root, "sub")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	for _, cwd := range []string{sub, t.TempDir(), other, home} {
		input := strings.Replace(payload("Bash", "ls"), root, cwd, 1)
		check("session scope "+cwd, "claude", pre, input, 42, "release witness "+root+"|"+cwd, "CLAUDE_PROJECT_DIR="+root)
	}
	write(filepath.Join(install, "projects", "other", "policy.json"), fmt.Sprintf(`{"schema":1,"id":"other","paths":[%q],"scope":"project-local","activated":false}`, other))
	write(id, "other")
	for range 2 {
		check("swapped id", "claude", pre, payload("Edit", "ls"), 42, "project-id")
		next()
	}
	write(id, "test")
	write(filepath.Join(install, "projects", "test", "index.json"), group("Edit", "wf", "scripts/hooks/wf.sh"))
	check("adopter index tamper", "claude", pre, payload("Bash", "ls"), 42, "differs from the release manifest")
}
