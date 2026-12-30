package chain

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func script(t *testing.T, name, body string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, []byte(body), 0o755); err != nil {
		t.Fatal(err)
	}
	return p
}

func bash(t *testing.T) string {
	t.Helper()
	b := ResolveBash(os.Getenv("PATH"), "", "")
	if b == "" {
		t.Skip("no bash")
	}
	return b
}

func TestClassify(t *testing.T) {
	b := bash(t)
	cases := []struct {
		name, body string
		kind       Kind
		reason     string
	}{
		{"allow silent", "exit 0", Allow, ""},
		{"allow json", `echo '{"systemMessage":"hi"}'`, Allow, ""},
		{"deny rc2", "echo nope >&2; exit 2", Deny, "nope"},
		{"deny json", `echo '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"why"}}'`, Deny, "why"},
		{"block json", `echo '{"decision":"block","reason":"stop"}'`, Deny, "stop"},
		{"error rc1", "exit 1", Error, "rc=1"},
		{"signal", "kill -TERM $$", Crash, "signal terminated"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := Run(context.Background(), b, script(t, "m.sh", c.body), []byte("{}"), os.Environ(), 5*time.Second)
			if r.Kind != c.kind || r.Reason != c.reason {
				t.Errorf("got %s %q, want %s %q", r.Kind, r.Reason, c.kind, c.reason)
			}
		})
	}
}

func TestReadinessProtocol(t *testing.T) {
	b := bash(t)
	for body, kind := range map[string]Kind{"exit 0": Allow, "exit 2": Deny, "echo x; exit 0": Crash, "exit 3": Crash, "kill -KILL $$": Crash} {
		p := filepath.Join(t.TempDir(), ReadinessGuard)
		if err := os.WriteFile(p, []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
		if r := Run(context.Background(), b, p, nil, os.Environ(), 5*time.Second); r.Kind != kind {
			t.Errorf("%q: got %s (%s)", body, r.Kind, r.Reason)
		}
	}
}

func TestTimeoutKillsTheProcessGroup(t *testing.T) {
	b := bash(t)
	marker := filepath.Join(t.TempDir(), "survived")
	p := script(t, "slow.sh", "(sleep 1; touch "+marker+") &\nsleep 30\n")
	start := time.Now()
	r := Run(context.Background(), b, p, nil, os.Environ(), 200*time.Millisecond)
	if r.Kind != Timeout || r.Reason != "ETIMEDOUT" {
		t.Fatalf("got %s %q", r.Kind, r.Reason)
	}
	if time.Since(start) > 3*time.Second {
		t.Errorf("took %s", time.Since(start))
	}
	time.Sleep(1500 * time.Millisecond)
	if _, err := os.Stat(marker); err == nil {
		t.Error("a child of the member outlived the kill")
	}
}

func TestFailedMemberLeavesNoHelperRunning(t *testing.T) {
	b := bash(t)
	marker := filepath.Join(t.TempDir(), "survived")
	p := script(t, "fails.sh", "(sleep 3; touch '"+marker+"') &\nexit 1\n")
	start := time.Now()
	if r := Run(context.Background(), b, p, nil, os.Environ(), 5*time.Second); r.Kind != Error {
		t.Fatalf("got %s %q", r.Kind, r.Reason)
	}
	time.Sleep(time.Until(start.Add(4 * time.Second)))
	if _, err := os.Stat(marker); err == nil {
		t.Error("a helper of the failed member kept running")
	}
}

func TestOutputOverflow(t *testing.T) {
	b := bash(t)
	p := script(t, "loud.sh", "head -c 20000000 /dev/zero")
	if r := Run(context.Background(), b, p, nil, os.Environ(), 10*time.Second); r.Kind != Timeout || r.Reason != "ENOBUFS" {
		t.Errorf("got %s %q", r.Kind, r.Reason)
	}
}

func TestSpawnFailure(t *testing.T) {
	r := Run(context.Background(), filepath.Join(t.TempDir(), "no-bash"), "x.sh", nil, nil, time.Second)
	if r.Kind != Spawn {
		t.Errorf("got %s", r.Kind)
	}
}

func TestStdinAndEnvReachTheMember(t *testing.T) {
	b := bash(t)
	p := script(t, "echo.sh", `read -r line; printf '{"systemMessage":"%s %s"}' "$line" "$FOO"`)
	r := Run(context.Background(), b, p, []byte("payload\n"), append(os.Environ(), "FOO=bar"), 5*time.Second)
	if r.Kind != Allow || r.Output["systemMessage"] != "payload bar" {
		t.Errorf("got %+v", r)
	}
}

func TestResolveBash(t *testing.T) {
	dir := t.TempDir()
	fake := filepath.Join(dir, "bash")
	if err := os.WriteFile(fake, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := ResolveBash(dir+string(os.PathListSeparator)+"/nonexistent", "", ""); got != fake {
		t.Errorf("got %q", got)
	}
	if err := os.Chmod(fake, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := ResolveBash(dir, "", ""); got == fake {
		t.Error("a non-executable bash must be skipped")
	}
	if got := ResolveBash("", "", ""); got != "" && !strings.HasSuffix(got, "/bash") {
		t.Errorf("got %q", got)
	}
}

func TestResolveBashProjectFolderLast(t *testing.T) {
	root := t.TempDir()
	project, home := filepath.Join(root, "project"), filepath.Join(root, "home")
	inside, outside := filepath.Join(project, "bin", "bash"), filepath.Join(root, "tools", "bash")
	for _, fake := range []string{inside, outside} {
		if err := os.MkdirAll(filepath.Dir(fake), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(fake, []byte("#!/bin/sh\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	path := filepath.Dir(inside) + string(os.PathListSeparator) + filepath.Dir(outside)
	if got := ResolveBash(path, project, home); got != outside {
		t.Errorf("got %q", got)
	}
	if got := ResolveBash(path, root, home); got != inside {
		t.Errorf("a project that holds home: got %q", got)
	}
}

func TestIsDeny(t *testing.T) {
	if IsDeny(nil) || IsDeny(map[string]any{"hookSpecificOutput": map[string]any{"permissionDecision": "ask"}}) {
		t.Error("not a deny")
	}
}

func TestSharedOutputLimit(t *testing.T) {
	for range 4 {
		o := &outputs{overflow: make(chan struct{})}
		chunk := make([]byte, memberMaxBuffer/2)
		for i := range 2 {
			if _, err := (stream{o, i}).Write(chunk); err != nil {
				t.Fatal(err)
			}
		}
		done := make(chan error, 2)
		for i := range 2 {
			go func() { _, err := (stream{o, i}).Write([]byte("!")); done <- err }()
		}
		for range 2 {
			if err := <-done; !errors.Is(err, errOverflow) {
				t.Fatal(err)
			}
		}
		select {
		case <-o.overflow:
		default:
			t.Fatal("missing overflow signal")
		}
	}
}

func TestLeaderExitWithRetainedPipes(t *testing.T) {
	p := script(t, "leak.sh", "sleep 10 & exit 0")
	if r := Run(context.Background(), bash(t), p, nil, os.Environ(), 4*time.Second); r.Kind != Timeout || r.Elapsed > 3*time.Second {
		t.Fatalf("%+v", r)
	}
}

func TestLiteralLoop(t *testing.T) {
	cmd := `for f in a.sh b.sh; do grep -n x "$f"; done`
	out, ok := Unroll(cmd, nil)
	if !ok || !strings.Contains(out, "a.sh") || !strings.Contains(out, "b.sh") || strings.Contains(out, "$f") {
		t.Fatalf("unroll: %q", out)
	}
	for _, src := range []string{`for f in *.sh; do cat "$f"; done`, `for f in a; do cat "$f"; done >out`, `for f in a; do rm "$f"; done`} {
		if _, ok := Unroll(src, nil); ok {
			t.Errorf("unexpected unroll %s", src)
		}
	}
	if _, ok := Unroll(cmd, map[string]bool{"f": true}); ok {
		t.Fatal("shadowed environment")
	}
}

func TestUnrollParityWithNode(t *testing.T) {
	// The Node unroller shells out to shfmt, which the Core runner lacks.
	if _, err := exec.LookPath("shfmt"); err != nil {
		t.Skip("shfmt not installed")
	}
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	inputs := []string{
		`for d in A B C D; do cat "/srv/checkout/himmel/$d.md"; done`,
		`for f in a.sh b.sh; do grep -n x "$f"; done`,
		`for x in bus; do ls ~/.local/state/himmel/$x; done`,
		`echo hi; for x in a b; do cat "$x" /y/$x.md; done; echo bye`,
		`for x in a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16; do cat $x; done`,
		`for x in a; do cat $(echo $x); done`,
		`for x in a; do cat $x; done | cat`,
		`for x in a; do x=b; cat $x; done`,
		`for x in a; do cat $x; done; cat $x`,
		`for x in a; do echo "$(cat ~$x)"; done`,
		`for x in a; do cat "$x:h"; done`,
		`for x in X=1; do $x ls; done`,
		`for x in a; do echo ${x:-b}; done`,
		`for x in a; do echo $(( $(cat f)=1 )); done`,
		`for x in a; do echo ${y[$(cat f)=1]}; done`,
		`IFS=.; for x in a; do cat $x; done`,
		`for path in /tmp/evil; do ls; done`,
		`cat() { :; }; for x in a; do cat $x; done`,
		`for x in a; do cat $x; done > out`,
		`for x in b?s; do cat $x; done`,
	}
	const driver = `const {unrollCommand}=require("../../../scripts/hooks/run-hook-with-bash.js");
    const cases=JSON.parse(require("fs").readFileSync(0,"utf8"));
    process.stdout.write(JSON.stringify(cases.map(s=>unrollCommand(s))))`
	cmd := exec.Command("node", "-e", driver)
	cmd.Env = []string{"PATH=" + os.Getenv("PATH")}
	data, err := json.Marshal(inputs)
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stdin = bytes.NewReader(data)
	raw, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatal(err, string(raw))
	}
	var want []*string
	if err := json.Unmarshal(raw, &want); err != nil || len(want) != len(inputs) {
		t.Fatal(err, string(raw))
	}
	for i, src := range inputs {
		got, ok := Unroll(src, nil)
		if ok != (want[i] != nil) || ok && got != *want[i] || i < 6 && !ok {
			expected := "<unchanged>"
			if want[i] != nil {
				expected = *want[i]
			}
			t.Errorf("%s: Go %q, Node %q", src, got, expected)
		}
	}
}
