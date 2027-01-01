package telemetry

import (
	"database/sql"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

type payload struct {
	Tool  string `json:"tool_name"`
	Input struct {
		Command string `json:"command"`
	} `json:"tool_input"`
	Error       string `json:"error"`
	Interrupted bool   `json:"is_interrupt"`
}

// The interrupt payload is synthetic: Claude Code 2.1.353 fired no failure
// hook for an interrupted call. The other two are captured.
func TestCapturedPayloads(t *testing.T) {
	for name, want := range map[string]string{"plain": "no-such-file", "timeout": "timeout", "interrupt-synthetic": "interrupted"} {
		raw, err := os.ReadFile(filepath.Join("testdata", "posttoolusefailure-"+name+".json"))
		if err != nil {
			t.Fatal(err)
		}
		var p payload
		if err := json.Unmarshal(raw, &p); err != nil {
			t.Fatal(err)
		}
		f := classify(Event{Harness: "claude", Name: "PostToolUseFailure", Tool: p.Tool, Command: p.Input.Command, Error: p.Error, Interrupted: p.Interrupted})
		if f.Class == nil || *f.Class != want {
			t.Errorf("%s: class %v, want %s", name, deref(f.Class), want)
		}
	}
}

func TestClasses(t *testing.T) {
	for want, message := range map[string]string{
		"timeout":      "Exit code 124\n",
		"killed":       "Exit code 137\n",
		"not-found":    "Exit code 1\nx: command not found",
		"permission":   "Exit code 1\nx: Permission denied",
		"no-such-file": "Exit code 1\ncat: x: No such file or directory",
		"syntax":       "Exit code 2\nsyntax error near x",
		"usage":        "Exit code 2\nusage: x",
		"network":      "Exit code 6\ncurl: (28) Connection timed out",
		"git":          "Exit code 128\nwarning\nfatal: not a git repository",
		"no-match":     "Exit code 1\n  ",
		"other":        "",
	} {
		f := classify(Event{Harness: "claude", Name: "PostToolUseFailure", Tool: "Bash", Error: message})
		if f.Class == nil || *f.Class != want {
			t.Errorf("%q: class %v, want %s", message, deref(f.Class), want)
		}
	}
}

func TestOnlyFailedClaudeBashIsClassed(t *testing.T) {
	for _, e := range []Event{
		{Harness: "codex", Name: "PostToolUseFailure", Tool: "Bash"},
		{Harness: "claude", Name: "PostToolUse", Tool: "Bash"},
		{Harness: "claude", Name: "PostToolUseFailure", Tool: "Read"},
	} {
		e.Command, e.Error = "git status", "Exit code 1\nx"
		if f := classify(e); f != (failure{}) {
			t.Errorf("%+v classed", e)
		}
	}
}

func TestProgram(t *testing.T) {
	bin := t.TempDir()
	if err := os.WriteFile(filepath.Join(bin, "tool"), []byte("#!/bin/sh\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	for command, want := range map[string]string{
		"  tool status":                       "tool",
		filepath.Join(bin, "tool") + " x":     "tool",
		"nosuchprog x":                        "<nil>",
		"./tool":                              "<nil>",
		"TOKEN=example-value tool":            "<nil>",
		`"my tool" x`:                         "<nil>",
		"ghp_" + strings.Repeat("a", 36) + "": "<nil>",
	} {
		if got := deref(program(command)); got != want {
			t.Errorf("%q: %s, want %s", command, got, want)
		}
	}
}

func TestExcerptHidesSecrets(t *testing.T) {
	// Built at run time so no scanner reads a credential in this file.
	secret := "ghp_" + strings.Repeat("a", 36)
	value := "example-value"
	for _, body := range []string{
		"bad " + secret,
		"bad ghs" + "_HIMMELFIXTURE_1234567_" + strings.Repeat("b", 20) + "." + strings.Repeat("aaaa.", 12),
		"TOKEN=" + value,
		"Token:\n" + value,
		"Authorization: Bearer " + value,
		`{"api_key": "` + value + `"}`,
		"https://user:" + value + "@host/x",
		strings.Repeat("x ", 95) + "TOKEN=" + value,
	} {
		got := deref(excerpt(body))
		if strings.Contains(got, "aaaa") || strings.Contains(got, "example") {
			t.Errorf("%q leaked as %q", body, got)
		}
	}
	sha := strings.Repeat("ab12", 10)
	if got := deref(excerpt(sha)); got != sha {
		t.Errorf("a commit id was redacted: %q", got)
	}
	if got := excerpt(strings.Repeat("é ", 300)); got == nil || len([]rune(*got)) != 200 {
		t.Errorf("not cut to 200 characters: %v", got)
	}
}

// The row goes through the real migration, so its CHECK constraints apply.
func TestWriteStoresFailure(t *testing.T) { synctest.Test(t, testWriteStoresFailure) }

func testWriteStoresFailure(t *testing.T) {
	migration, err := os.ReadFile("../../../scripts/storage/schema/telemetry/005-hook-runs.sql")
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "t.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	if _, err := db.Exec(string(migration) + "INSERT INTO meta VALUES('cutover:hook-runs','1:x'),('min_writer','1');"); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"PostToolUseFailure", "PostToolUse"} {
		closedWrite(t, path, Event{Harness: "claude", Name: name, Tool: "Bash", Version: "v", Verdict: "allow", Command: "ls x", Error: "Exit code 2\nls: x: No such file or directory", Start: time.Now()}, io.Discard)
	}
	var got string
	rows := "SELECT group_concat(coalesce(fail_class,'-')||' '||coalesce(fail_exit,'-')||' '||coalesce(fail_program,'-')||' '||coalesce(fail_excerpt,'-'),';') FROM (SELECT * FROM hook_runs ORDER BY id)"
	if err := db.QueryRow(rows).Scan(&got); err != nil {
		t.Fatal(err)
	}
	if want := "no-such-file 2 ls ls: x: No such file or directory;- - - -"; got != want {
		t.Fatalf("rows %q, want %q", got, want)
	}
}

func deref(s *string) string {
	if s == nil {
		return "<nil>"
	}
	return *s
}

func TestRedactHidesSchemeCredentials(t *testing.T) {
	for _, line := range []string{"curl -H 'Authorization: Bearer abc123'", "Authorization: Basic abc123"} {
		if got := redact(line, 120); strings.Contains(got, "abc123") {
			t.Errorf("%q leaked as %q", line, got)
		}
	}
}
