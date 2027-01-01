package dispatch

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"himmel/core/internal/integrity"
)

func TestReportingExceptionScope(t *testing.T) {
	root := t.TempDir()
	r := run{opts: Options{Project: root, Env: []string{"HIMMEL_CONSOLE_LEG=1", "HIMMEL_CONSOLE_NAME=chief"}}, checker: &integrity.Checker{Project: root}, event: "PreToolUse"}
	script := filepath.Join(root, contextGuardRel)
	if err := os.MkdirAll(filepath.Dir(script), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(script, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	drift := integrity.Verdict{RelPath: contextGuardRel, Reason: "not the anchor tip"}
	for _, tc := range []struct {
		tool, to string
		want     bool
	}{{"SendMessage", "chief", true}, {"ListAgents", "", true}, {"SendMessage", "other", false}, {"Bash", "", false}} {
		r.call = Call{Tool: tc.tool, Input: map[string]any{"tool_input": map[string]any{"to": tc.to}}}
		if skip, _ := r.integrityException(script, drift); skip != tc.want {
			t.Fatal(tc)
		}
	}
	doc := filepath.Join(root, "worker.md")
	r.call = Call{Tool: "Bash", Command: "bash " + r.reportAppendScript() + " '" + doc + "' 'BLOCKED — refused'"}
	if r.reportCallKind(reportCtx{doc: doc}) != "append-results" {
		t.Fatal("report blocked")
	}
	r.call.Command += " && echo extra"
	if r.reportCallKind(reportCtx{doc: doc}) != "" {
		t.Fatal("compound report allowed")
	}
	watchdog := filepath.Join(root, watchdogRel)
	if err := os.WriteFile(watchdog, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if skip, _ := r.integrityException(watchdog, integrity.Verdict{RelPath: watchdogRel, Reason: "not the anchor tip"}); !skip {
		t.Fatal("watchdog drift")
	}
	if skip, _ := r.integrityException(watchdog, integrity.Verdict{RelPath: watchdogRel, Reason: "anchor rewind"}); skip {
		t.Fatal("watchdog waived rewind")
	}
	r.call = Call{Tool: "ListAgents"}
	drift.RelPath = "scripts/lib/common.sh"
	if skip, _ := r.integrityException(script, drift); skip {
		t.Fatal("unrelated drift waived")
	}
}

func TestPreflightNoSideEffects(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/allow.sh", `touch "$HOME/ran"`)
	f.write("registry/guards.index.json", `{"format":1,"groups":[
 {"id":"a","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"}]},
 {"id":"b","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"}]}]}`)
	for _, o := range []Options{f.opts("claude", "PreToolUse"), f.opts("claude", "PreToolUse", "allow.sh", "wf-missing.sh")} {
		if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "chain member") {
			t.Fatal(d.Stderr)
		}
		if _, err := os.Stat(filepath.Join(f.project, "ran")); !os.IsNotExist(err) {
			t.Fatal("preflight executed an earlier member")
		}
	}
}

func TestMandatoryWindow(t *testing.T) {
	now := time.Now()
	start := func(declared bool, left time.Duration) *run {
		return &run{declared: declared, deadline: now.Add(55 * time.Second), declaredDeadline: now.Add(left)}
	}
	for _, c := range []struct {
		r       *run
		mustRun bool
		want    time.Duration
	}{
		{start(true, 165*time.Second), true, 60 * time.Second},
		{start(true, 40*time.Second), true, 40 * time.Second},
		{start(true, 165*time.Second), false, 15 * time.Second},
		{start(false, 0), true, 15 * time.Second},
	} {
		got := c.r.bound(member{mustRun: c.mustRun}, now.Add(50*time.Second))
		if got > c.want || got < c.want-5*time.Second {
			t.Errorf("declared %v, must run %v: %s, want %s", c.r.declared, c.mustRun, got, c.want)
		}
	}
}

// A mandatory check may take longer than its plain window and still decides;
// one that never answers is refused.
func TestSlowMandatoryCheckDecidesAndAHangIsRefused(t *testing.T) {
	f := newFixture(t)
	for _, c := range []struct {
		seconds string
		deny    bool
	}{{"1.2", false}, {"60", true}} {
		o := f.opts("claude", "PreToolUse", "slow-hard.sh")
		o.EntryTimeoutS = 61
		o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=900", "SLOW_S="+c.seconds)
		o.Start = time.Now()
		d := f.dispatch(o, bashCall("ls"))
		if d.Deny != c.deny || c.deny != strings.Contains(d.Stderr, "did not evaluate this call within its 3600ms window") {
			t.Errorf("a check of %s s: %+v", c.seconds, d)
		}
	}
}

func TestLifecycleAndUnsupportedAsk(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "SessionStart", "raw.sh", "ctx-a.sh")
	o.Lifecycle = true
	d := f.dispatch(o, []byte(`{"hook_event_name":"SessionStart"}`))
	if d.Deny || strings.Count(string(d.Stdout), "\n") != 2 {
		t.Fatalf("%s %s", d.Stderr, d.Stdout)
	}
	if d = f.dispatch(f.opts("antigravity", "PreToolUse", "ctx-b.sh"), bashCall("ls")); !d.Deny {
		t.Fatal("lost ask")
	}
}

func TestActivation(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse")
	r := run{opts: o, deadline: time.Now().Add(5 * time.Second)}
	if err := os.Remove(filepath.Join(f.project, ".git", "himmel", "project-id")); err != nil {
		t.Fatal(err)
	}
	if got := r.projectState(f.project, f.project, true); got.state != inert {
		t.Fatal(got)
	}
	f.write(".himmel/project.conf", "activated=true\n")
	if got := r.projectState(f.project, f.project, true); got.state != inert {
		t.Fatalf("untracked overlay: %+v", got)
	}
	cmd := exec.Command("git", "add", "--", ".himmel/project.conf")
	cmd.Dir = f.project
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	f.write(".himmel/config.json", `{"firstContact":"ask"}`)
	if got := r.resolveScope(); got.state != refused || !strings.Contains(got.notice, "first contact") {
		t.Fatal(got)
	}
	f.write(".himmel/config.json", "{}")
	f.write(".himmel/bin/himmel", "#!/bin/sh\n[ \"$2\" = --first-contact ] || exit 1\necho fixture >.git/himmel/project-id\n")
	if got := r.resolveScope(); got.state != activated || got.engine.ID != "fixture" {
		t.Fatal(got)
	}
}

func TestFirstContactLock(t *testing.T) {
	f := newFixture(t)
	r := run{opts: f.opts("claude", "PreToolUse")}
	dir := filepath.Join(f.project, ".git", "himmel")
	id := filepath.Join(dir, "project-id")
	if err := os.Remove(id); err != nil {
		t.Fatal(err)
	}
	f.write(".himmel/bin/himmel", "#!/bin/sh\necho fixture >.git/himmel/project-id\n")
	path := filepath.Join(dir, ".wire.lock")
	holder, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = holder.Close() }()
	if err := syscall.Flock(int(holder.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	r.deadline = start.Add(100 * time.Millisecond)
	got := r.firstContact(f.project, f.project, dir)
	if got.state != refused || !strings.Contains(got.notice, "setup in progress") || time.Now().Before(r.deadline) || time.Since(start) >= time.Second {
		t.Errorf("held lock after %v: %+v", time.Since(start), got)
	}
	if _, err := os.Stat(id); !os.IsNotExist(err) {
		t.Error("wired while locked")
	}

	if err := syscall.Flock(int(holder.Fd()), syscall.LOCK_UN); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(dir, ".wire-lock"), 0o700); err != nil {
		t.Fatal(err)
	}
	r.deadline = time.Now().Add(5 * time.Second)
	if got := r.firstContact(f.project, f.project, dir); got.state != activated {
		t.Fatalf("unheld file and stale directory blocked wiring: %+v", got)
	}
	before, statErr := holder.Stat()
	if statErr != nil {
		t.Fatal(statErr)
	}
	if after, err := os.Stat(path); err != nil || !os.SameFile(before, after) {
		t.Fatal("lock inode was removed or replaced")
	}
	if err := syscall.Flock(int(holder.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatalf("lock still held after wiring: %v", err)
	}
}

func TestFirstContactRefusesLockSymlink(t *testing.T) {
	f := newFixture(t)
	r := run{opts: f.opts("claude", "PreToolUse"), deadline: time.Now().Add(5 * time.Second)}
	dir := filepath.Join(f.project, ".git", "himmel")
	if err := os.Symlink("project-id", filepath.Join(dir, ".wire.lock")); err != nil {
		t.Fatal(err)
	}
	if got := r.firstContact(f.project, f.project, dir); got.state != refused {
		t.Fatal("accepted symlinked lock")
	}
}

func TestHookEnvStripsShellOptions(t *testing.T) {
	f := newFixture(t)
	o := f.opts("claude", "PreToolUse", "trig.sh")
	o.Env = append(o.Env, "SHELLOPTS=noexec", "BASHOPTS=xtrace", "PS4=trace", "CDPATH=/tmp")
	env := hookEnv(o.Env, f.project, o.Event, Call{})
	for _, key := range []string{"SHELLOPTS", "BASHOPTS", "PS4", "CDPATH"} {
		if envValue(env, key) != "" {
			t.Errorf("guard inherited %s", key)
		}
	}
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "trigger fired") {
		t.Fatalf("guard did not run and deny: deny=%t stderr=%q", d.Deny, d.Stderr)
	}
}

func TestRegistrySelection(t *testing.T) {
	f := newFixture(t)
	workflow := strings.Replace(registryJSON, `"id": "trig", "tier": "hard"`, `"id": "trig", "tier": "workflow"`, 1)
	f.write("scripts/guardrails/guards.json", strings.Replace(workflow, `"id": "trig"`, `"id":"trig","module":"workflow","harnesses":["claude"],"group":{"claude":["test"]},"order":{"test":2},"timeoutS":2`, 1))
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"trig","script":"scripts/hooks/trig.sh","order":2}]}]}`)
	f.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","modules":{"workflow":false}}`)
	o := f.opts("claude", "PreToolUse")
	if d := f.dispatch(o, bashCall("ls")); d.Deny || len(d.Event.Members) != 0 {
		t.Fatal("module off", d.Stderr)
	}
	f.write(".himmel/project.conf", "modules.workflow=true\n")
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || len(d.Event.Members) != 1 || d.Event.Members[0].Budget != 2000 {
		t.Fatal("raised module", d.Stderr, d.Event.Members)
	}
	if d := f.dispatch(f.opts("codex", "PreToolUse"), bashCall("ls")); d.Deny || len(d.Event.Members) != 0 {
		t.Fatal("wrong harness", d.Stderr)
	}
	if _, err := DecodeIndex([]byte(`{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"a","script":"a.sh","order":2},{"guard":"b","script":"b.sh","order":1}]}]}`)); err == nil {
		t.Fatal("unsorted group accepted")
	}
}

func TestInertNeverSkip(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/guard-chief-kill.sh", "echo protected >&2; exit 2")
	f.write("scripts/guardrails/guards.json", strings.Replace(registryJSON, `"trig.sh"`, `"guard-chief-kill.sh"`, 1))
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"hard-missing","script":"scripts/hooks/hard-missing.sh"},{"guard":"trig","script":"scripts/hooks/guard-chief-kill.sh"}]}]}`)
	o := f.opts("claude", "PreToolUse")
	o.Config.Project = t.TempDir()
	f.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":false,"scope":"project-local","paths":["`+f.project+`"]}`)
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "protected") || !strings.Contains(d.Stderr, "inactive") {
		t.Fatal(d.Stderr)
	}
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "protected") || strings.Contains(d.Stderr, "inactive") {
		t.Fatal(d.Stderr)
	}
}

func TestTriggerOwnership(t *testing.T) {
	f := newFixture(t)
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"trig","script":"scripts/hooks/trig.sh","trigger":"never"}]}]}`)
	if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "trigger mismatch") {
		t.Fatalf("index supplied its own trigger: %+v", d)
	}
	for _, pattern := range []string{"absent(", "^rm (foo|bar)", "^(ls|rm)", "r?m", "rm.*bar"} {
		if !(IndexMember{Trigger: pattern}).triggered(Call{Command: "rm bar"}) {
			t.Errorf("skipped %q", pattern)
		}
	}
}

func TestProjectStateRecordListing(t *testing.T) {
	f := newFixture(t)
	gitFixture(t, f) // No project-id.
	r := run{}
	for _, entry := range []string{".DS_Store", "draft/index.json"} {
		t.Run(entry, func(t *testing.T) {
			home := &fixture{t: t, project: t.TempDir()}
			home.write(".himmel/projects/"+entry, "{}")
			const policy = ".himmel/projects/fixture/policy.json"
			home.write(policy, `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":["`+home.project+`"]}`)
			if got := r.projectState(f.project, home.project, true); got.state != inert {
				t.Fatalf("unrelated repository: %+v", got)
			}
			home.write(policy, `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":["`+f.project+`"]}`)
			if got := r.projectState(f.project, home.project, true); got.state != refused || got.notice != orphanText {
				t.Fatalf("listed repository: %+v", got)
			}
		})
	}
	for _, entry := range []string{"linked project", "linked policy", "non-regular policy", "malformed policy"} {
		t.Run(entry, func(t *testing.T) {
			home := &fixture{t: t, project: t.TempDir()}
			home.write(".himmel/projects/draft/index.json", "{}")
			root := filepath.Join(home.project, ".himmel", "projects")
			const policy = ".himmel/projects/draft/policy.json"
			var err error
			switch entry {
			case "linked project":
				err = os.Symlink("draft", filepath.Join(root, "alias"))
			case "linked policy":
				err = os.Symlink("index.json", filepath.Join(home.project, policy))
			case "non-regular policy":
				err = os.Mkdir(filepath.Join(home.project, policy), 0o700)
			case "malformed policy":
				home.write(policy, "{")
			}
			if err != nil {
				t.Fatal(err)
			}
			if got := r.projectState(f.project, home.project, true); got.state != refused || !strings.Contains(got.notice, "cannot read the engine records") {
				t.Fatalf("unsafe record: %+v", got)
			}
		})
	}
}

func TestLinkedRecordPath(t *testing.T) {
	f := newFixture(t)
	gitFixture(t, f)
	physical, err := filepath.EvalSymlinks(f.project)
	if err != nil {
		t.Fatal(err)
	}
	scratch := t.TempDir()
	alias := filepath.Join(scratch, "alias")
	if err := os.Symlink(physical, alias); err != nil {
		t.Fatal(err)
	}
	home := &fixture{t: t, project: t.TempDir()}
	home.write(".himmel/projects/fixture/policy.json", fmt.Sprintf(
		`{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":[%q]}`, alias,
	))

	r := run{}
	t.Run("listed without project ID", func(t *testing.T) {
		if got := r.projectState(physical, home.project, true); got.state != refused || got.notice != orphanText {
			t.Fatalf("listed repository: %+v", got)
		}
	})
	t.Run("unlisted sibling", func(t *testing.T) {
		if got := r.projectState(scratch, home.project, true); got.state != inert {
			t.Fatalf("unlisted repository: %+v", got)
		}
	})
	t.Run("valid ID binds descendant", func(t *testing.T) {
		f.write(".git/himmel/project-id", "fixture")
		dir := filepath.Join(physical, "scripts")
		if got := r.recordState(home.project, "fixture", dir, ""); got.state != activated {
			t.Fatalf("listed descendant: %+v", got)
		}
	})
}

func TestRecordBinding(t *testing.T) {
	f := newFixture(t)
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"}]}]}`)
	o := f.opts("claude", "PreToolUse")
	f.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":["`+f.project+`"]}`)
	f.write("sub/file", "")
	alias := filepath.Join(t.TempDir(), "alias")
	if err := os.Symlink(filepath.Join(f.project, "sub"), alias); err != nil {
		t.Fatal(err)
	}
	o.Config.Project = alias
	if d := f.dispatch(o, bashCall("ls")); d.Deny || len(d.Event.Members) != 1 {
		t.Fatalf("resolved parent: %+v", d)
	}
	f.write(".git/himmel/project-id", "other")
	for _, fields := range []string{
		`"activated":false`,
		`"activated":true`,
		`"activated":true,"paths":[]`,
		`"activated":false,"paths":["` + f.project + "-other" + `"]`,
	} {
		f.write(".himmel/projects/other/policy.json", `{"schema":1,"id":"other","scope":"project-local",`+fields+`}`)
		d := f.dispatch(o, bashCall("ls"))
		if !d.Deny || !strings.Contains(d.Stderr, "project-id") {
			t.Fatalf("%s: %+v", fields, d)
		}
	}
}

// A chain member ignores the entry budget the registry records as timeoutS.
func TestChainMemberKeepsMemberWindow(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/guardrails/guards.json", strings.Replace(registryJSON, `"id": "trig"`, `"id":"trig","timeoutS":180`, 1))
	f.write("scripts/hooks/trig.sh", "#!/bin/bash\nsleep 5\n")
	o := f.opts("claude", "PreToolUse", "trig.sh")
	o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=600")
	if d := f.dispatch(o, bashCall("ls")); !strings.Contains(d.Stderr, "600ms window") {
		t.Fatalf("member did not get the per-member window: deny=%t stderr=%q", d.Deny, d.Stderr)
	}
}

func TestListedPathWithoutGitRefuses(t *testing.T) {
	f := newFixture(t)
	home := &fixture{t: t, project: t.TempDir()}
	dir := t.TempDir()
	home.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","paths":["`+dir+`"]}`)
	r := run{}
	if got := r.projectState(dir, home.project, true); got.state != refused || got.notice != orphanText {
		t.Fatalf("listed path without git: %+v", got)
	}
	if got := r.projectState(f.project+"/scripts", home.project, true); got.state == refused && got.notice == orphanText {
		t.Fatalf("unlisted path refused as orphaned: %+v", got)
	}
}

// An index member's own timeout wins over the registry's entry budget.
func TestIndexMemberTimeoutWins(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/guardrails/guards.json", strings.Replace(registryJSON, `"id": "trig"`, `"id":"trig","group":{"claude":["test"]},"order":{"test":2},"timeoutS":180`, 1))
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"test","event":"PreToolUse","members":[{"guard":"trig","script":"scripts/hooks/trig.sh","order":2,"timeout_s":1}]}]}`)
	f.write("scripts/hooks/trig.sh", "#!/bin/bash\nsleep 5\n")
	if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls")); !strings.Contains(d.Stderr, "1000ms window") {
		t.Fatalf("index timeout lost: deny=%t stderr=%q", d.Deny, d.Stderr)
	}
}

func TestSessionStartMatcherUsesSource(t *testing.T) {
	idx, err := DecodeIndex([]byte(`{"format":1,"groups":[{"id":"s","event":"SessionStart","matcher":"compact","members":[{"guard":"trig","script":"scripts/hooks/trig.sh"}]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(idx.Select("SessionStart", "claude", "startup")) != 0 || len(idx.Select("SessionStart", "claude", "compact")) != 1 {
		t.Fatal("the matcher was not applied to the source")
	}
}
