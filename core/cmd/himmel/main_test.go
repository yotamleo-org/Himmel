package main

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/cli"
)

// TestBinaryAudit builds this test executable to run the real command router
// against its private installation, even on an installed developer machine.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == "hook" {
		os.Exit(run(os.Args[1:], cli.HookIO{
			Stdin: os.Stdin, Stdout: os.Stdout, Stderr: os.Stderr,
			Env: os.Environ(), Start: time.Now(), LoginHome: os.Getenv("HOME"),
		}))
	}
	os.Exit(m.Run())
}

func TestRunExitMapping(t *testing.T) {
	cases := []struct {
		name       string
		args       []string
		want       int
		wantStdout bool
	}{
		{"no command", nil, exitUsage, false},
		{"unknown command", []string{"frobnicate"}, exitUsage, false},
		{"hook without flags", []string{"hook"}, exitUsage, false},
		{"hook with an unknown harness", []string{"hook", "--harness", "nope", "--event", "PreToolUse", "--project", "/nonexistent"}, exitUsage, false},
		{"config without a verb", []string{"config"}, exitUsage, false},
		{"version", []string{"version"}, exitOK, true},
		{"version json", []string{"version", "--json"}, exitOK, true},
		{"version bad flag", []string{"version", "--bogus"}, exitUsage, false},
		{"version extra arg", []string{"version", "x"}, exitUsage, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var out, errOut bytes.Buffer
			got := run(c.args, cli.HookIO{Stdout: &out, Stderr: &errOut, Stdin: strings.NewReader("")})
			if got != c.want {
				t.Fatalf("run(%q) = %d, want %d (stderr %q)", c.args, got, c.want, errOut.String())
			}
			if got == 42 {
				t.Fatal("42 is reserved for a deliberate deny")
			}
			if (out.Len() > 0) != c.wantStdout {
				t.Errorf("stdout %q, want output=%v", out.String(), c.wantStdout)
			}
			if c.want == exitOK && errOut.Len() != 0 {
				t.Errorf("unexpected stderr: %q", errOut.String())
			}
			if c.want != exitOK && errOut.Len() == 0 {
				t.Error("a failing call must say why on stderr")
			}
		})
	}
}

func TestRunVersionJSONIsOneObject(t *testing.T) {
	var out bytes.Buffer
	if rc := run([]string{"version", "--json"}, cli.HookIO{Stdout: &out, Stderr: &bytes.Buffer{}}); rc != exitOK {
		t.Fatalf("rc = %d", rc)
	}
	dec := json.NewDecoder(strings.NewReader(out.String()))
	var v map[string]any
	if err := dec.Decode(&v); err != nil {
		t.Fatal(err)
	}
	if dec.More() {
		t.Fatal("more than one JSON value on stdout")
	}
}
