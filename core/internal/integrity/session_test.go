package integrity

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Where the runner refuses, the program must not judge the file as good.
func TestSessionRecordVerdictAsTheRunner(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("needs node on PATH")
	}
	runner, err := filepath.Abs(filepath.Join("..", "..", "..", "scripts", "hooks", "hook-integrity.js"))
	if err != nil {
		t.Fatal(err)
	}
	const (
		member = "scripts/hooks/member.sh"
		lib    = "scripts/hooks/lib/part.sh"
		data   = "scripts/guardrails/guards.json"
		helper = "scripts/guardrails/helper.sh"
		deeper = "scripts/lib/deeper.sh"
		guard  = "scripts/lib/test-run-guard"
		loaded = "scripts/lib/loaded.sh"
	)
	files := map[string]string{
		member: ". \"$CLAUDE_PROJECT_DIR/" + lib + "\"\nhere=$(cd \"$(dirname \"$0\")\" && pwd)\nbash \"$here/../guardrails/helper.sh\"\n",
		lib:    "part=1\n", data: "{}\n",
		helper: "bash \"$(dirname \"$0\")/../lib/deeper.sh\"\n", deeper: "bash \"$(dirname \"$0\")/test-run-guard\"\n",
		guard: ". \"$CLAUDE_PROJECT_DIR/" + loaded + "\"\n", loaded: "part=3\n",
	}
	for _, c := range []struct {
		name  string
		ok    bool
		apart func(dir, records string, pins map[string]any)
	}{
		{"unchanged", true, func(string, string, map[string]any) {}},
		{"changed member", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, member), "exit 0\n") }},
		{"changed lib", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, lib), "part=2\n") }},
		{"changed data", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, data), "[]\n") }},
		{"deleted data", false, func(dir, _ string, _ map[string]any) { _ = os.Remove(filepath.Join(dir, data)) }},
		{"member without a pin", true, func(_, _ string, pins map[string]any) { delete(pins, member) }},
		{"emptied helper that the check starts", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, helper), "") }},
		{"helper that became a link to a compared file", false, func(dir, _ string, _ map[string]any) {
			_ = os.Remove(filepath.Join(dir, helper))
			if err := os.Symlink(filepath.Join(dir, lib), filepath.Join(dir, helper)); err != nil {
				t.Fatal(err)
			}
		}},
		{"deleted helper", false, func(dir, _ string, _ map[string]any) { _ = os.Remove(filepath.Join(dir, helper)) }},
		{"helper without a pin", false, func(_, _ string, pins map[string]any) { delete(pins, helper) }},
		{"changed helper of the helper", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, deeper), "exit 0\n") }},
		{"changed file that a helper without an ending loads", false, func(dir, _ string, _ map[string]any) { put(t, filepath.Join(dir, loaded), "part=4\n") }},
		{"lib without a pin", false, func(_, _ string, pins map[string]any) { delete(pins, lib) }},
		{"data without a pin", false, func(_, _ string, pins map[string]any) { delete(pins, data) }},
		{"pin that is no text", true, func(_, _ string, pins map[string]any) { pins[member] = 7 }},
		{"unresolved source", false, func(dir, _ string, pins map[string]any) {
			put(t, filepath.Join(dir, member), ". \"$ELSEWHERE/x.sh\"\n")
			delete(pins, member)
		}},
		{"no record", true, func(_, records string, _ map[string]any) { put(t, filepath.Join(records, "gone"), "") }},
		{"record made and gone", false, func(_, records string, _ map[string]any) {
			put(t, filepath.Join(records, "gone"), "")
			put(t, filepath.Join(records, "s.recorder"), "done\n")
		}},
		{"record that is no object", true, func(_, records string, _ map[string]any) { put(t, filepath.Join(records, "text"), "") }},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir, records := t.TempDir(), t.TempDir()
			pins := map[string]any{}
			for rel, body := range files {
				put(t, filepath.Join(dir, rel), body)
				pins[rel] = GitBlobSHA1([]byte(body))
			}
			c.apart(dir, records, pins)
			raw, err := json.Marshal(map[string]any{"pins": pins})
			if err != nil {
				t.Fatal(err)
			}
			if _, statErr := os.Stat(filepath.Join(records, "text")); statErr == nil {
				raw = []byte(`"text"`)
			}
			if _, statErr := os.Stat(filepath.Join(records, "gone")); statErr != nil {
				put(t, filepath.Join(records, "s.json"), string(raw))
			}
			script := filepath.Join(dir, member)
			s, err := OpenSessionRecord(records, dir, "s")
			if err == nil {
				_, err = s.VerifyCheck(script)
			}
			cmd := exec.Command("node", "-e", `const h=require(process.argv[1]);process.stdout.write(String(h.verifyProjectHookIntegrity(process.argv[2],"s").ok))`, runner, script)
			cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + t.TempDir(), "CLAUDE_PROJECT_DIR=" + dir, "HIMMEL_HOOK_INTEGRITY_DIR=" + records}
			out, nodeErr := cmd.CombinedOutput()
			if nodeErr != nil {
				t.Fatalf("%v %s", nodeErr, out)
			}
			if got := strings.TrimSpace(string(out)) == "true"; got != c.ok || (err == nil) != c.ok {
				t.Errorf("runner ok=%v, program %v, want ok=%v", got, err, c.ok)
			}
		})
	}
}

func put(t *testing.T, path, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}
