package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestRunExitMapping(t *testing.T) {
	cases := []struct {
		name       string
		args       []string
		want       int
		wantStdout bool
	}{
		{"no command", nil, exitUsage, false},
		{"unknown command", []string{"frobnicate"}, exitUsage, false},
		{"hook is not built yet", []string{"hook"}, exitUsage, false},
		{"version", []string{"version"}, exitOK, true},
		{"version json", []string{"version", "--json"}, exitOK, true},
		{"version bad flag", []string{"version", "--bogus"}, exitUsage, false},
		{"version extra arg", []string{"version", "x"}, exitUsage, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var out, errOut bytes.Buffer
			got := run(c.args, &out, &errOut)
			if got != c.want {
				t.Fatalf("run(%q) = %d, want %d (stderr %q)", c.args, got, c.want, errOut.String())
			}
			if (out.Len() > 0) != c.wantStdout {
				t.Errorf("stdout %q, want output=%v", out.String(), c.wantStdout)
			}
			if c.want != exitOK && errOut.Len() == 0 {
				t.Error("a failing call must say why on stderr")
			}
		})
	}
}

func TestRunVersionJSONIsOneObject(t *testing.T) {
	var out bytes.Buffer
	if rc := run([]string{"version", "--json"}, &out, &bytes.Buffer{}); rc != exitOK {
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
