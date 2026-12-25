package cli

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Each form of the policy file gets the same answer from the program as from
// today's policy.mjs, for a guard and for a limit.
func TestPolicyFileAsToday(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("today's side needs node")
	}
	source, err := os.ReadFile(filepath.Join("..", "..", "..", "scripts", "lib", "policy.mjs"))
	if err != nil {
		t.Fatal(err)
	}
	base := t.TempDir()
	cfg, registry := filepath.Join(base, "config.json"), filepath.Join(base, "guardrails", "guards.json")
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	quoted, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	mjs := filepath.Join(base, "lib", "policy.mjs")
	write(mjs, string(source))
	write(filepath.Join(base, "lib", "policy-home.cjs"), "module.exports = { policyConfigPath: () => "+string(quoted)+" };\n")
	write(registry, `{"guards":[{"id":"made-up","tier":"workflow","defaultMode":"off","allowedModes":["off","warn","enforce"],"script":"made-up.sh"}],"limits":{"made.up":{"type":"integer","default":7}}}`)

	for _, c := range []struct {
		label string
		text  *string
	}{
		{"missing", nil},
		{"empty", new("")},
		{"not JSON", new("{x")},
		{"a list", new("[]")},
		{"null", new("null")},
		{"policy a list", new(`{"policy":[]}`)},
		{"policy null", new(`{"policy":null}`)},
		{"policy a string", new(`{"policy":"x"}`)},
		{"policy.guards a list", new(`{"policy":{"guards":[]}}`)},
	} {
		if err := os.Remove(cfg); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		if c.text != nil {
			write(cfg, *c.text)
		}
		for kind, key := range map[string]string{"guard": "made-up", "limit": "made.up"} {
			node := exec.Command("node", mjs, "explain", kind, key)
			node.Dir = base
			today, err := node.Output()
			var exit *exec.ExitError
			if err != nil && !errors.As(err, &exit) {
				t.Fatal(err)
			}
			var program bytes.Buffer
			refused := RunConfig([]string{"resolve", "--project", base, "--registry", registry, "--config", cfg, "--" + kind, key, "--json"}, &program)
			var want, got struct {
				Value any    `json:"value"`
				Layer string `json:"layer"`
			}
			if err == nil {
				if e := json.Unmarshal(today, &want); e != nil {
					t.Fatal(e)
				}
			}
			if refused == nil {
				if e := json.Unmarshal(program.Bytes(), &got); e != nil {
					t.Fatal(e)
				}
			}
			if (err != nil) != (refused != nil) || want != got {
				t.Errorf("%s, %s: program %v %v, today %v %v", c.label, kind, got, refused, want, err)
			}
			t.Logf("%s, %s: program %v refused=%v, today %v refused=%v", c.label, kind, got, refused != nil, want, err != nil)
		}
	}
}
