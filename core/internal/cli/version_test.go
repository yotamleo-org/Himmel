package cli

import (
	"bytes"
	"encoding/json"
	"runtime"
	"runtime/debug"
	"strings"
	"testing"
)

func TestModuleVersion(t *testing.T) {
	bi := &debug.BuildInfo{Deps: []*debug.Module{
		{Path: "example.com/other", Version: "v1.0.0"},
		{Path: shellModule, Version: "v3.15.0"},
	}}
	if got := moduleVersion(bi, shellModule); got != "v3.15.0" {
		t.Fatalf("moduleVersion = %q, want v3.15.0", got)
	}
	replaced := &debug.BuildInfo{Deps: []*debug.Module{
		{Path: shellModule, Version: "v3.15.0", Replace: &debug.Module{Path: "../sh", Version: "v3.15.1"}},
	}}
	if got := moduleVersion(replaced, shellModule); got != "v3.15.1" {
		t.Fatalf("replaced moduleVersion = %q, want v3.15.1", got)
	}
	if got := moduleVersion(&debug.BuildInfo{}, shellModule); got != "" {
		t.Fatalf("absent moduleVersion = %q, want empty", got)
	}
	if got := moduleVersion(nil, shellModule); got != "" {
		t.Fatalf("nil build info = %q, want empty", got)
	}
}

func TestRunVersionJSON(t *testing.T) {
	var out bytes.Buffer
	if err := RunVersion([]string{"--json"}, &out); err != nil {
		t.Fatalf("RunVersion: %v", err)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(out.Bytes(), &raw); err != nil {
		t.Fatalf("not JSON: %v\n%s", err, out.String())
	}
	for _, k := range []string{"version", "triple", "go", "mvdan_sh", "schemas", "index_formats"} {
		if _, ok := raw[k]; !ok {
			t.Errorf("missing key %q in %s", k, out.String())
		}
	}
	if string(raw["schemas"]) == "{}" || string(raw["index_formats"]) != "[1]" {
		t.Errorf("schemas/index_formats must match the embedded schemas and decoder, got %s and %s", raw["schemas"], raw["index_formats"])
	}
	var v VersionInfo
	if err := json.Unmarshal(out.Bytes(), &v); err != nil {
		t.Fatal(err)
	}
	if want := runtime.GOOS + "-" + runtime.GOARCH; v.Triple != want {
		t.Errorf("triple = %q, want %q", v.Triple, want)
	}
}

func TestRunVersionText(t *testing.T) {
	var out bytes.Buffer
	if err := RunVersion(nil, &out); err != nil {
		t.Fatalf("RunVersion: %v", err)
	}
	if !strings.HasPrefix(out.String(), "himmel "+Version+" ") {
		t.Errorf("text output = %q", out.String())
	}
}

func TestWriteVersionTextNotLinked(t *testing.T) {
	var out bytes.Buffer
	if err := writeVersion(&out, VersionInfo{Version: "v0", Triple: "linux-amd64", Go: "go1"}, false); err != nil {
		t.Fatal(err)
	}
	if want := "himmel v0 linux-amd64 (go1, mvdan.cc/sh/v3 not linked)\n"; out.String() != want {
		t.Errorf("got %q, want %q", out.String(), want)
	}
}

func TestRunVersionRejectsBadArgs(t *testing.T) {
	for _, args := range [][]string{{"--nope"}, {"extra"}, {"--json", "extra"}} {
		var out bytes.Buffer
		if err := RunVersion(args, &out); err == nil {
			t.Errorf("RunVersion(%q) = nil error", args)
		}
		if out.Len() != 0 {
			t.Errorf("RunVersion(%q) wrote stdout %q", args, out.String())
		}
	}
}
