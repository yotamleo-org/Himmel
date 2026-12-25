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
	"time"
)

func TestEngineParity(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	root := project(t)
	source, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{"scripts/lib", "scripts/hooks/lib", "scripts/guardrails", "scripts/harnesses"} {
		paths, globErr := filepath.Glob(filepath.Join(source, dir, "*"))
		if globErr != nil {
			t.Fatal(globErr)
		}
		for _, p := range paths {
			info, e := os.Lstat(p)
			if e != nil {
				t.Fatal(e)
			}
			if !info.Mode().IsRegular() || strings.HasPrefix(info.Name(), "test-") {
				continue
			}
			copyFile(t, p, filepath.Join(root, dir, info.Name()))
		}
	}
	copyFile(t, filepath.Join(source, "scripts", "chokepoints.json"), filepath.Join(root, "scripts", "chokepoints.json"))
	copyFile(t, filepath.Join(source, "scripts", "hooks", "lib-cmdpos-clean.sh"), filepath.Join(root, "scripts", "hooks", "lib-cmdpos-clean.sh"))
	guards := []string{"block-read-secrets.sh", "block-destructive-commands.sh", "block-git-stash.sh", "block-chokepoint-env-prefix.sh"}
	for i, name := range guards {
		guards[i] = filepath.Join(root, "scripts", "hooks", name)
		raw, readErr := os.ReadFile(filepath.Join(source, "scripts", "hooks", name))
		if readErr != nil {
			t.Fatal(readErr)
		}
		trace := []byte(`echo "${0##*/}" >> "$HOME/spawns"` + "\n")
		if writeErr := os.WriteFile(guards[i], append(trace, raw...), 0o600); writeErr != nil {
			t.Fatal(writeErr)
		}
	}
	for _, rel := range []string{
		"lint/check-new-comments.sh", "lint/comment-count.awk", "lint/ticket-refs.awk", "lint/ticket-ref-allow.tsv", "lint/comment-baseline.tsv",
		"context-fill.sh", "handover/chief-kit/salus_marked.py", "hooks/simulate-memory-edit.js",
		"hooks/memory-line-check.sh", "hooks/block-backend-tier.sh", "lib/test-run-guard",
		"qmd/vocab-expand.py", "himmelctl/lib/config-keys.json",
		"hooks/block-new-comment-edit.sh", "hooks/guard-worker-context-handoff.sh",
		"hooks/block-agy-salus-egress.sh", "hooks/guard-memory-capture.sh",
		"hooks/block-himmel-config-writes.sh", "hooks/block-mcp-when-plugin-exists.sh",
	} {
		copyFile(t, filepath.Join(source, "scripts", rel), filepath.Join(root, "scripts", rel))
	}
	for _, args := range [][]string{{"add", "scripts"}, {"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "guards"}} {
		cmd := exec.Command("git", args...)
		cmd.Dir = root
		if out, e := cmd.CombinedOutput(); e != nil {
			t.Fatal(e, string(out))
		}
	}
	home := t.TempDir()
	spawns := func() string {
		t.Helper()
		path := filepath.Join(home, "spawns")
		raw, readErr := os.ReadFile(path)
		if readErr != nil || len(raw) == 0 {
			t.Fatal("no guards executed", readErr)
		}
		if removeErr := os.Remove(path); removeErr != nil {
			t.Fatal(removeErr)
		}
		return string(raw)
	}
	env := []string{"HOME=" + home, "PATH=" + os.Getenv("PATH"), "CLAUDE_PROJECT_DIR=" + root, "RUN_HOOK_CHAIN_SKIP_LOG=/dev/null"}
	helperParity(t, source, root, home, env)
	for _, command := range []string{"ls -la", "cat .env", "grep FOO .env", "cat ~/.ssh/id_rsa", "echo hello > out.txt", "head -n 3 README.md", "cat secrets/.env.local", "git status", "less .env.production", "cp .env /tmp/x", "git stash", "rm -rf /", `for f in a b; do cat "$f"; done`, `for f in .env test; do cat "$f"; done`} {
		// Node unrolls loops through shfmt, which the Core runner lacks.
		if _, lookErr := exec.LookPath("shfmt"); lookErr != nil && strings.HasPrefix(command, "for ") {
			continue
		}
		payload, _ := json.Marshal(map[string]any{"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": map[string]string{"command": command}, "cwd": root})
		node := exec.Command("node", append([]string{filepath.Join(source, "scripts", "hooks", "run-hook-with-bash.js"), "--chain"}, guards[:4]...)...)
		node.Dir = root
		node.Env = env
		node.Stdin = bytes.NewReader(payload)
		var exit *exec.ExitError
		nodeOut, e := node.CombinedOutput()
		if e != nil && (!errors.As(e, &exit) || exit.ExitCode() != 2) {
			t.Fatalf("node: %v %s", e, nodeOut)
		}
		want := spawns()
		payload = append([]byte(`{"session_id":"parity",`), payload[1:]...)
		var out, stderr bytes.Buffer
		rc := RunHook(append([]string{"--harness", "claude", "--event", "PreToolUse", "--project", root, "--chain"}, guards[:4]...), HookIO{LoginHome: home, Stdin: bytes.NewReader(payload), Stdout: &out, Stderr: &stderr, Env: env, Start: time.Now()})
		if got := spawns(); got != want {
			t.Errorf("%s: Node spawns %q, core %q", command, want, got)
		}
		if (rc != 0 && rc != exitBlock) || (rc == exitBlock) != (e != nil) || strings.Contains(stderr.String(), "cannot be vouched") || strings.Contains(stderr.String(), "himmel: DENY") {
			t.Errorf("%s: node=%v %.160s core=%d %.350s", command, e, nodeOut, rc, stderr.String())
		}
	}
}

func copyFile(t *testing.T, from, to string) {
	t.Helper()
	raw, err := os.ReadFile(from)
	if err != nil {
		t.Fatal(err)
	}
	if mkdirErr := os.MkdirAll(filepath.Dir(to), 0o700); mkdirErr != nil {
		t.Fatal(mkdirErr)
	}
	if writeErr := os.WriteFile(to, raw, 0o600); writeErr != nil {
		t.Fatal(writeErr)
	}
}

func helperParity(t *testing.T, source, root, home string, env []string) {
	t.Helper()
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	memory := filepath.Join(home, ".claude", "projects", "test", "memory", "MEMORY.md")
	write(memory, "- old\n")
	transcript := filepath.Join(home, "transcript.jsonl")
	write(transcript, "{}\n")
	cache := fmt.Sprintf("%x.json", sha256.Sum256([]byte(transcript)))
	write(filepath.Join(home, ".claude", "plugins", "claude-hud", "context-cache", cache), fmt.Sprintf(`{"used_percentage":10,"context_window_size":200000,"saved_at":%d}`, time.Now().UnixMilli()))
	audit := filepath.Join(home, "audit")
	env = append(env, "HIMMEL_CONFIG_AUDIT_DIR="+audit, "HIMMEL_CONSOLE_LEG=1", "HIMMEL_CONSOLE_NAME=worker", "HIMMEL_WORKER_SESSION_CONTEXT_MODE=compact")
	for _, tc := range []struct {
		guard, tool string
		input       map[string]string
		deny        bool
		want        string
	}{
		{"block-new-comment-edit", "Write", map[string]string{"file_path": filepath.Join(root, "new.js"), "content": "const a = 1;\n// added here\n"}, true, "new-comment-edit:"},
		{"guard-worker-context-handoff", "Bash", map[string]string{"command": "ls"}, false, ""},
		{"block-agy-salus-egress", "Bash", map[string]string{"command": "git push"}, false, ""},
		{"guard-memory-capture", "Edit", map[string]string{"file_path": memory, "old_string": "old", "new_string": "short"}, false, ""},
		{"guard-memory-capture", "Edit", map[string]string{"file_path": memory, "old_string": "old", "new_string": strings.Repeat("X", 500)}, true, "line-too-long"},
		{"block-himmel-config-writes", "Bash", map[string]string{"command": "himmelctl config set policy.guards.read-clamp off"}, true, "block-himmel-config-writes:"},
		{"block-mcp-when-plugin-exists", "mcp__plugin_atlassian_atlassian__lookupJiraAccountId", map[string]string{}, true, "block-backend-tier:"},
	} {
		t.Run(tc.guard, func(t *testing.T) {
			guard := filepath.Join(root, "scripts", "hooks", tc.guard+".sh")
			doc := map[string]any{"hook_event_name": "PreToolUse", "tool_name": tc.tool, "tool_input": tc.input, "cwd": root, "transcript_path": transcript}
			payload, _ := json.Marshal(doc)
			node := exec.Command("node", filepath.Join(source, "scripts", "hooks", "run-hook-with-bash.js"), "--chain", guard)
			node.Dir, node.Env, node.Stdin = root, env, bytes.NewReader(payload)
			nodeOut, err := node.CombinedOutput()
			if (err != nil) != tc.deny || err != nil && node.ProcessState.ExitCode() != 2 || !strings.Contains(string(nodeOut), tc.want) {
				t.Fatalf("Node %v: %s", err, nodeOut)
			}
			checkAudit := func() {
				t.Helper()
				if tc.guard != "block-himmel-config-writes" {
					return
				}
				log := filepath.Join(audit, "audit.jsonl")
				raw, readErr := os.ReadFile(log)
				if readErr != nil || !bytes.Contains(raw, []byte("denied")) {
					t.Fatal("missing denial audit", readErr)
				}
				if removeErr := os.Remove(log); removeErr != nil {
					t.Fatal(removeErr)
				}
			}
			checkAudit()
			doc["session_id"] = "parity"
			payload, _ = json.Marshal(doc)
			var out, stderr bytes.Buffer
			rc := RunHook([]string{"--harness", "claude", "--event", "PreToolUse", "--project", root, "--chain", guard}, HookIO{LoginHome: home, Stdin: bytes.NewReader(payload), Stdout: &out, Stderr: &stderr, Env: env, Start: time.Now()})
			if (rc != 0 && rc != exitBlock) || (rc == exitBlock) != tc.deny || !strings.Contains(stderr.String()+out.String(), tc.want) || !tc.deny && stderr.Len() != 0 {
				t.Fatalf("core %d: %s %s", rc, stderr.String(), out.String())
			}
			checkAudit()
		})
	}
}
