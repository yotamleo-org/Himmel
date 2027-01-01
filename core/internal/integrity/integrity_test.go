package integrity

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	_ "himmel/core/internal/cleangit"
)

type fixture struct {
	t       *testing.T
	project string
	origin  string
	state   string
	home    string
}

func (f *fixture) run(dir string, args ...string) string {
	f.t.Helper()
	cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false"}, args...)...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		f.t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

func (f *fixture) write(rel, body string) {
	f.t.Helper()
	p := filepath.Join(f.project, rel)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		f.t.Fatal(err)
	}
}

func (f *fixture) commitAndPush(msg string) {
	f.run(f.project, "add", "-A")
	f.run(f.project, "commit", "-q", "-m", msg)
	f.run(f.project, "push", "-q", "origin", "HEAD:main")
	f.run(f.project, "fetch", "-q", "origin")
}

const guardBody = "#!/usr/bin/env bash\n. \"$(dirname \"$0\")/../lib/common.sh\"\nexit 0\n"

func newFixture(t *testing.T) *fixture {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("git not on PATH")
	}
	root := t.TempDir()
	f := &fixture{t: t, project: filepath.Join(root, "proj"), origin: filepath.Join(root, "origin.git"), state: filepath.Join(root, "state"), home: filepath.Join(root, "home")}
	f.run(root, "init", "-q", "--bare", f.origin)
	f.run(root, "init", "-q", f.project)
	f.run(f.project, "remote", "add", "origin", f.origin)
	f.write("scripts/hooks/guard.sh", guardBody)
	f.write("scripts/lib/common.sh", "x=1\n")
	f.write("scripts/guardrails/guards.json", "{}\n")
	f.write("scripts/hooks/guard-t3-thread-tools.sh", "exit 0\n")
	f.write("tools/extra.sh", "echo extra\n")
	f.write("README", "not pinned\n")
	f.commitAndPush("init")
	return f
}

func (f *fixture) checker(session string) *Checker {
	return &Checker{Dir: f.state, Project: f.project, Session: session}
}

func (f *fixture) pinned(session string) *Checker {
	f.t.Helper()
	c := f.checker(session)
	bin := filepath.Join(f.project, "README")
	if _, err := c.Pin(bin, bin); err != nil {
		f.t.Fatal(err)
	}
	return &Checker{Dir: f.state, Project: f.project, Session: session}
}

func TestPinWritesTheRecordUnderState(t *testing.T) {
	f := newFixture(t)
	t.Setenv("HOME", f.home)
	core := filepath.Join(f.project, "README")
	r, err := f.checker("s1").Pin(core, core)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(f.state, "s1.json")
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o400 {
		t.Errorf("mode %v", st.Mode().Perm())
	}
	if _, ok := r.Pins["scripts/hooks/guard.sh"]; !ok {
		t.Errorf("guard not pinned: %v", r.Pins)
	}
	if _, ok := r.Pins["scripts/guardrails/guards.json"]; !ok {
		t.Error("guard data not pinned")
	}
	for _, rel := range []string{"README", "tools/extra.sh"} {
		if _, ok := r.Pins[rel]; ok {
			t.Errorf("%s pinned", rel)
		}
	}
	if !r.v2() || r.AnchorRef != "refs/remotes/origin/main" || r.Core == "" || r.Launcher == "" {
		t.Errorf("record %+v", r)
	}
	if _, statErr := os.Stat(filepath.Join(f.home, ".claude", "himmel")); !os.IsNotExist(statErr) {
		t.Error("nothing may be written under ~/.claude/himmel")
	}
	again, err := f.checker("s1").Pin(core, core)
	if err != nil || again.Core != r.Core {
		t.Errorf("a second pin must keep the first record: %+v %v", again, err)
	}
	if dir, err := DefaultDir(); err != nil || dir != filepath.Join(f.home, ".himmel", "state", "integrity") {
		t.Errorf("DefaultDir %q %v", dir, err)
	}
}

func TestUnsafeSession(t *testing.T) {
	c := &Checker{Dir: t.TempDir(), Session: "../x"}
	if c.RecordPath() != "" {
		t.Error("an unsafe session id has no record path")
	}
	if _, err := c.Pin("", ""); err == nil {
		t.Error("Pin must refuse an unsafe session id")
	}
}

func TestCleanMemberPasses(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	if v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh")); !v.OK {
		t.Fatalf("%+v", v)
	}
}

func TestTamperedGuardDenies(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	f.write("scripts/hooks/guard.sh", guardBody+"# tampered\n")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || v.RelPath != "scripts/hooks/guard.sh" || v.Reason != "not the anchor tip" {
		t.Fatalf("%+v", v)
	}
	if msg := Message("guard.sh", v); !strings.Contains(msg, "DENY guard.sh") || !strings.Contains(msg, "Re-pin refused: not the anchor tip") {
		t.Errorf("message %q", msg)
	}
}

func TestTamperedSourcedLibDenies(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	f.write("scripts/lib/common.sh", "x=2\n")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || v.RelPath != "scripts/lib/common.sh" {
		t.Fatalf("%+v", v)
	}
}

func TestTamperedGuardDataDenies(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	f.write("scripts/guardrails/guards.json", "{\"guards\":[]}\n")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || v.RelPath != "scripts/guardrails/guards.json" {
		t.Fatalf("%+v", v)
	}
}

func TestUnresolvedSourceDenies(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/dyn.sh", "source \"$SOMEWHERE/lib.sh\"\n")
	f.commitAndPush("dyn")
	c := f.pinned("s")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "dyn.sh"))
	if v.OK || !strings.HasPrefix(v.Reason, sourcedDeny+"unresolved source statement") {
		t.Fatalf("%+v", v)
	}
	if !strings.Contains(Message("dyn.sh", v), "cannot be vouched for") {
		t.Error("sourced-lib message")
	}
}

func TestRepinToAnchorTip(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	next := guardBody + "# reviewed change\n"
	f.write("scripts/hooks/guard.sh", next)
	f.commitAndPush("change")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if !v.OK {
		t.Fatalf("a merged edit on the anchor line must re-pin: %+v", v)
	}
	raw, err := os.ReadFile(filepath.Join(f.state, "s.json"))
	if err != nil {
		t.Fatal(err)
	}
	var r Record
	if err := json.Unmarshal(raw, &r); err != nil {
		t.Fatal(err)
	}
	if r.Pins["scripts/hooks/guard.sh"] != GitBlobSHA1([]byte(next)) {
		t.Error("the pin did not move to the tip's bytes")
	}
	if r.Anchor != f.run(f.project, "rev-parse", "origin/main") {
		t.Error("the anchor did not move to the tip")
	}
}

func TestNoRepinOffAnchor(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	f.write("scripts/hooks/guard.sh", guardBody+"# local only\n")
	f.run(f.project, "commit", "-q", "-am", "local")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || v.Reason != "not the anchor tip" {
		t.Fatalf("a commit off the anchor line must not re-pin: %+v", v)
	}
}

func TestAnchorRewindDenies(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	path := filepath.Join(f.state, "s.json")
	raw, _ := os.ReadFile(path)
	var r Record
	_ = json.Unmarshal(raw, &r)
	f.run(f.project, "checkout", "-q", "--orphan", "other")
	f.write("scripts/hooks/guard.sh", "exit 0\n")
	f.run(f.project, "add", "-A")
	f.run(f.project, "commit", "-q", "-m", "orphan")
	r.Anchor = f.run(f.project, "rev-parse", "HEAD")
	f.run(f.project, "checkout", "-q", "main")
	_ = os.Chmod(path, 0o600)
	body, _ := json.Marshal(r)
	if err := os.WriteFile(path, body, 0o600); err != nil {
		t.Fatal(err)
	}
	f.write("scripts/hooks/guard.sh", guardBody+"# next\n")
	f.commitAndPush("next")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || v.Reason != "anchor rewind" {
		t.Fatalf("%+v", v)
	}
}

func TestUnpinnedLibAdoptedOnlyOnAnchorLine(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/uses-tools.sh", ". \"$(dirname \"$0\")/../../tools/extra.sh\"\n")
	f.commitAndPush("uses tools")
	c := f.pinned("s")
	script := filepath.Join(f.project, "scripts", "hooks", "uses-tools.sh")
	if v := c.VerifyMember(script); !v.OK {
		t.Fatalf("a committed lib must be adopted: %+v", v)
	}
	c2 := f.pinned("s2")
	f.write("tools/extra.sh", "echo changed\n")
	v := c2.VerifyMember(script)
	if v.OK || !strings.Contains(v.Reason, "no session pin vouches") {
		t.Fatalf("%+v", v)
	}
}

func TestMissingRecordDenies(t *testing.T) {
	f := newFixture(t)
	c := f.checker("never-pinned")
	v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || !strings.HasPrefix(v.Reason, missingRecord) {
		t.Fatalf("%+v", v)
	}
	if !strings.Contains(Message("guard.sh", v), "missing or unreadable") {
		t.Error("missing-record message")
	}
	if err := os.MkdirAll(f.state, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(f.state, "bad.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if v := f.checker("bad").VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh")); v.OK {
		t.Error("an unreadable record must deny")
	}
}

func TestNeverBypassLabel(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	f.write("scripts/hooks/guard-t3-thread-tools.sh", "exit 1\n")
	script := filepath.Join(f.project, "scripts", "hooks", "guard-t3-thread-tools.sh")
	if !c.IsNeverBypassHook(script) || c.IsNeverBypassHook(filepath.Join(f.project, "scripts", "hooks", "guard.sh")) {
		t.Fatal("IsNeverBypassHook")
	}
	v := c.VerifyMember(script)
	if v.OK || !strings.HasPrefix(v.Reason, neverBypass) {
		t.Fatalf("%+v", v)
	}
	if !strings.Contains(Message("x", v), "never bypassed") {
		t.Error("never-bypass message")
	}
}

func TestForeignAndEscapingPaths(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	outside := filepath.Join(t.TempDir(), "outside.sh")
	if err := os.WriteFile(outside, []byte("exit 0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if v := c.VerifyMember(outside); v.OK {
		t.Error("a foreign member must deny")
	}
	link := filepath.Join(f.project, "scripts", "hooks", "escape.sh")
	if err := os.Symlink(outside, link); err != nil {
		t.Fatal(err)
	}
	v := c.VerifyMember(link)
	if v.OK || !strings.HasPrefix(v.Reason, escapesDeny) {
		t.Fatalf("%+v", v)
	}
	if !strings.Contains(Message("escape.sh", v), "outside the project") {
		t.Error("escapes message")
	}
	loop := filepath.Join(f.project, "scripts", "hooks", "loop.sh")
	if err := os.Symlink(loop, loop); err != nil {
		t.Fatal(err)
	}
	if v := c.VerifyMember(loop); v.OK {
		t.Error("a symlink loop must deny")
	} else if !strings.Contains(Message("loop.sh", v), "could not be walked") && !strings.HasPrefix(v.Reason, escapesDeny) {
		t.Errorf("loop verdict %+v", v)
	}
	if v := (&Checker{}).VerifyMember(outside); v.OK {
		t.Error("verification needs a project")
	}
}

func TestVerifyCore(t *testing.T) {
	f := newFixture(t)
	bin := filepath.Join(t.TempDir(), "himmel")
	if err := os.WriteFile(bin, []byte("v1"), 0o755); err != nil {
		t.Fatal(err)
	}
	c := f.checker("s")
	if _, err := c.Pin(bin, bin); err != nil {
		t.Fatal(err)
	}
	if v := c.VerifyCore(bin, bin); !v.OK {
		t.Fatalf("%+v", v)
	}
	if err := os.WriteFile(bin, []byte("v2"), 0o755); err != nil {
		t.Fatal(err)
	}
	if v := c.VerifyCore(bin, bin); v.OK || !strings.Contains(v.Reason, "himmel differs") {
		t.Fatalf("a binary swapped after the pin must deny: %+v", v)
	}
	if v := f.checker("unpinned").VerifyCore(bin, bin); v.OK {
		t.Error("a missing record must deny")
	}
}

func TestRecordFailure(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	if got := c.PendingFailure(); got != "" {
		t.Fatalf("pending %q", got)
	}
	if err := c.RecordFailure("first"); err != nil {
		t.Fatal(err)
	}
	if err := c.RecordFailure("second"); err != nil {
		t.Fatal(err)
	}
	fresh := f.checker("s")
	if got := fresh.PendingFailure(); got != "first" {
		t.Errorf("pending %q", got)
	}
	nf := f.checker("new")
	if err := nf.RecordFailure("early"); err != nil {
		t.Fatal(err)
	}
	if got := f.checker("new").PendingFailure(); got != "early" {
		t.Errorf("a failure before the pin must still be kept: %q", got)
	}
	if got := f.checker("none").PendingFailure(); got != "" {
		t.Errorf("no record: %q", got)
	}
}

func TestAliasChain(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	dir := filepath.Join(f.project, "scripts", "hooks")
	for _, name := range []string{"alias.sh", "hop.sh"} {
		target := "guard.sh"
		if name == "hop.sh" {
			target = "alias.sh"
		}
		if err := os.Symlink(target, filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
		if v := c.VerifyMember(filepath.Join(dir, name)); v.OK {
			t.Fatal("alias accepted")
		}
	}
}

func TestLockContention(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("s")
	unlock, err := c.lock()
	if err != nil {
		t.Fatal(err)
	}
	if _, checkerErr := f.checker("s").lock(); checkerErr == nil {
		t.Error("a held lock must not be taken twice")
	}
	unlock()
	f.write("scripts/hooks/guard.sh", guardBody+"# drift\n")
	hold, err := c.lock()
	if err != nil {
		t.Fatal(err)
	}
	defer hold()
	v := f.checker("s").VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh"))
	if v.OK || !strings.Contains(v.Reason, "record lock") {
		t.Fatalf("%+v", v)
	}
}

func TestReleaseIndex(t *testing.T) {
	base := t.TempDir()
	runtimeDir := t.TempDir()
	body := []byte("clean")
	dir := filepath.Join(base, "projects", "a")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "index.json")
	if err := os.WriteFile(path, body, 0o600); err != nil {
		t.Fatal(err)
	}
	manifest := filepath.Join(runtimeDir, "manifest.json")
	if err := os.WriteFile(manifest, []byte(`{"files":{"projects/a/index.json":"`+sha256sum(body)+`"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &Checker{Dir: t.TempDir(), Project: runtimeDir, Session: "release", Release: true}
	if _, err := c.Pin(manifest, manifest); err != nil {
		t.Fatal(err)
	}
	if _, v := c.ReadProjectIndex(base, "a"); !v.OK {
		t.Fatal(v.Reason)
	}
	if err := os.WriteFile(path, []byte("dirty"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, v := c.ReadProjectIndex(base, "a"); v.OK {
		t.Fatal("edited release index")
	}
}

func TestChannelRelease(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("release")
	c.Channel = "stable"
	f.write("scripts/hooks/guard.sh", guardBody+"# release\n")
	f.commitAndPush("released")
	f.run(f.project, "tag", "v1.0.0")
	f.write("scripts/hooks/guard.sh", guardBody+"# next\n")
	f.commitAndPush("next")
	f.write("scripts/hooks/guard.sh", guardBody+"# release\n")
	if v := c.VerifyMember(filepath.Join(f.project, "scripts", "hooks", "guard.sh")); !v.OK {
		t.Fatal(v.Reason)
	}
}

func TestFailureContention(t *testing.T) {
	f := newFixture(t)
	c := f.pinned("race")
	done := make(chan error, 4)
	for range 4 {
		go func() { done <- f.checker("race").RecordFailure("drift") }()
	}
	for range 4 {
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
	if c.PendingFailure() != "drift" {
		t.Fatal("lost failure")
	}
}

func TestNodeVerdictParity(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	f := newFixture(t)
	f.write("scripts/lib/common.sh", "source\u00a0\"$(dirname \"$0\")/../lib/nested.sh\"\n")
	f.write("scripts/lib/nested.sh", "echo nested\n")
	f.write("scripts/hooks/starter.sh", "here=\"$(cd \"$(dirname \"$0\")\" && pwd)\"\nlib=\"$here/../lib\"\nbash \"$lib/start.sh\"\n")
	f.write("scripts/lib/start.sh", "node \"$(dirname \"$0\")/tool.js\"\n")
	f.write("scripts/lib/tool.js", "process.exit(0);\n")
	f.commitAndPush("nested")
	c := f.pinned("parity")
	script := filepath.Join(f.project, "scripts", "hooks", "guard.sh")
	oracle := func(path string, want bool) {
		t.Helper()
		cmd := exec.Command("node", "-e", `const v=require('../../../scripts/hooks/hook-integrity.js').verifyProjectHookIntegrity(process.argv[1],"parity");console.log(JSON.stringify(v))`, path)
		cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + f.home, "CLAUDE_PROJECT_DIR=" + f.project, "HIMMEL_HOOK_INTEGRITY_DIR=" + f.state}
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatal(err, string(out))
		}
		var node struct {
			OK bool `json:"ok"`
		}
		if json.Unmarshal(out, &node) != nil {
			t.Fatal(string(out))
		}
		got := c.VerifyMember(path)
		if got.OK != want || node.OK != want {
			t.Fatalf("node %s, core %+v, want %v", out, got, want)
		}
	}
	starter := filepath.Join(f.project, "scripts", "hooks", "starter.sh")
	oracle(starter, true)
	f.write("scripts/lib/tool.js", "process.exit(1);\n")
	oracle(starter, false)
	oracle(script, true)
	f.write("scripts/lib/nested.sh", "echo tampered\n")
	oracle(script, false)
	alias := filepath.Join(f.project, "scripts", "hooks", "alias.sh")
	if err := os.Symlink(script, alias); err != nil {
		t.Fatal(err)
	}
	oracle(alias, false)
}

func TestExecutedHelpers(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/guard.sh", `bash "${BASH_SOURCE[0]%/*}/../lib/helper.sh"`)
	// The runner never judges an executed helper's source statements.
	f.write("scripts/lib/helper.sh", ". $picked_at_run_time\nexec \"$(dirname \"$0\")/nested.sh\"\n")
	f.write("scripts/lib/nested.sh", "echo original\n")
	f.commitAndPush("helpers")
	c := f.pinned("helpers")
	path := filepath.Join(f.project, "scripts", "hooks", "guard.sh")
	if v := c.VerifyMember(path); !v.OK {
		t.Fatal(v.Reason)
	}
	f.write("scripts/lib/nested.sh", "echo substituted\n")
	if c.VerifyMember(path).OK {
		t.Fatal("modified helper passed")
	}
}
