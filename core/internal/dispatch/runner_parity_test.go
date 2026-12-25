package dispatch

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestTruncatedInputRefuses(t *testing.T) {
	f := newFixture(t)
	for _, c := range []struct {
		harness, event, body string
		deny                 bool
	}{
		{"claude", "PreToolUse", `"tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":true`, true},
		{"claude", "PermissionRequest", `"tool_name":"mcp__x__y","tool_input":{},"toolInputTruncated":true`, true},
		{"codex", "PreToolUse", `"tool_name":"apply_patch","tool_input":{"input":"x"},"toolInputTruncated":true`, true},
		{"antigravity", "PreToolUse", `"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}},"toolInputTruncated":true`, true},
		{"claude", "PreToolUse", `"tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":false`, false},
		{"claude", "PostToolUse", `"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":true`, false},
	} {
		d := f.dispatch(f.opts(c.harness, c.event, "allow.sh"), []byte(`{`+c.body+`}`))
		ran := len(d.Event.Members) != 0
		if d.Deny != c.deny || ran == c.deny || strings.Contains(d.Stderr, "truncated") != c.deny {
			t.Errorf("%s %s %s: deny=%v ran=%v stderr=%q", c.harness, c.event, c.body, d.Deny, ran, d.Stderr)
		}
	}
}

func TestModuleOffKeepsHardChecks(t *testing.T) {
	f := newFixture(t)
	reg := registryJSON
	for _, id := range []string{"trig", "wf-deny"} {
		reg = strings.Replace(reg, `"id": "`+id+`"`, `"id":"`+id+`","module":"extra"`, 1)
	}
	f.write("scripts/guardrails/guards.json", reg)
	f.write("registry/guards.index.json", `{"format":1,"groups":[
 {"id":"hard","event":"PreToolUse","matcher":"Bash","members":[{"guard":"trig","script":"scripts/hooks/trig.sh"}]},
 {"id":"wf","event":"PreToolUse","matcher":"Write","members":[{"guard":"wf-deny","script":"scripts/hooks/wf-deny.sh"}]}]}`)
	f.write(".himmel/projects/fixture/policy.json", `{"schema":1,"id":"fixture","activated":true,"scope":"project-local","modules":{"extra":false}}`)
	o := f.opts("claude", "PreToolUse")
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "trigger fired") {
		t.Errorf("a hard check runs with its module off: %+v", d)
	}
	if d := f.dispatch(o, []byte(`{"tool_name":"Write","tool_input":{"file_path":"x"}}`)); d.Deny || len(d.Event.Members) != 0 {
		t.Errorf("a workflow check is left out with its module off: %+v", d)
	}
}

func TestLaterCheckKeepsMinimumWindow(t *testing.T) {
	now := time.Now()
	m := member{window: 10 * time.Second}
	r := run{deadline: now.Add(30 * time.Second)}
	if got := r.bound(m, now.Add(100*time.Millisecond), &groupResult{}); got != minMemberTimeout {
		t.Errorf("a nearly spent chain budget leaves %s, want %s", got, minMemberTimeout)
	}
	if got := r.bound(m, now.Add(-time.Second), &groupResult{}); got != minMemberTimeout {
		t.Errorf("a spent chain budget leaves %s, want %s", got, minMemberTimeout)
	}
	if got := r.bound(m, now.Add(5*time.Second), &groupResult{}); got <= 4*time.Second || got > 5*time.Second {
		t.Errorf("an open chain budget still bounds the check: %s", got)
	}
	r.deadline = now.Add(100 * time.Millisecond)
	if got := r.bound(m, now.Add(5*time.Second), &groupResult{}); got >= minMemberTimeout {
		t.Errorf("the entry deadline still wins: %s", got)
	}
}

func TestLoneCheckHasTheEntryTime(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/trig.sh", "sleep 1\necho 'trigger fired' >&2; exit 2\n")
	f.write("registry/guards.index.json", `{"format":1,"groups":[
 {"id":"lone","event":"PreToolUse","matcher":"Bash","members":[{"guard":"trig","script":"scripts/hooks/trig.sh"}]},
 {"id":"pair","event":"PreToolUse","matcher":"Write","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"},{"guard":"trig","script":"scripts/hooks/trig.sh"}]}]}`)
	o := f.opts("claude", "PreToolUse")
	o.Env = append(o.Env, "RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=600", "RUN_HOOK_CHAIN_BUDGET_MS=700")
	d := f.dispatch(o, bashCall("ls"))
	if !d.Deny || !strings.Contains(d.Stderr, "trigger fired") || d.Event.Members[0].Budget <= 700 || d.Event.Members[0].Budget > 55_000 {
		t.Errorf("a lone check has the time of its entry: %+v", d)
	}
	d = f.dispatch(o, []byte(`{"tool_name":"Write","tool_input":{"file_path":"x"}}`))
	if !d.Deny || strings.Contains(d.Stderr, "trigger fired") || !strings.Contains(d.Stderr, "did not evaluate this call within its") {
		t.Errorf("a chain member keeps its own window: %+v", d)
	}
}

func TestPermissionAnswerSurvivesTheMerge(t *testing.T) {
	const event = "PermissionRequest"
	answer := func(behavior, message string) string {
		b, _ := json.Marshal(map[string]any{"hookSpecificOutput": map[string]any{"hookEventName": event, "decision": map[string]any{"behavior": behavior, "message": message}}})
		return "echo '" + string(b) + "'\n"
	}
	allow, deny := answer("allow", "yes"), answer("deny", "no")
	note := `echo '{"systemMessage":"note"}'` + "\n"
	for _, c := range []struct {
		name, first, second, behavior, message string
	}{
		{"deny first", deny, allow, "deny", "no"},
		{"deny second", allow, deny, "deny", "no"},
		{"allow with a note", allow, note, "allow", "yes"},
	} {
		f := newFixture(t)
		f.write("scripts/hooks/ctx-a.sh", c.first)
		f.write("scripts/hooks/ctx-b.sh", c.second)
		payload := []byte(strings.Replace(string(bashCall("ls")), "PreToolUse", event, 1))
		d := f.dispatch(f.opts("claude", event, "ctx-a.sh", "ctx-b.sh"), payload)
		want := map[string]any{"hookEventName": event, "decision": map[string]any{"behavior": c.behavior, "message": c.message}}
		if got := hso(t, d.Stdout); d.Deny || !reflect.DeepEqual(got, want) {
			t.Errorf("%s: %+v, want %+v", c.name, got, want)
		}
	}
	f := newFixture(t)
	f.write("scripts/hooks/ctx-a.sh", `echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","decision":{"behavior":"allow"}}}'`+"\n")
	d := f.dispatch(f.opts("claude", "PreToolUse", "ctx-a.sh", "raw.sh"), bashCall("ls"))
	if _, kept := hso(t, d.Stdout)["decision"]; kept || !strings.Contains(d.Stderr, "dropping unmergeable key hookSpecificOutput.decision") {
		t.Errorf("another event drops the key as before: %s %s", d.Stdout, d.Stderr)
	}
}

func TestPreCompactBlocks(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/wf-deny.sh", `echo '{"decision":"block","reason":"checkpoint first"}'; echo 'checkpoint first' >&2; exit 2`+"\n")
	payload := []byte(`{"session_id":"s","hook_event_name":"PreCompact","trigger":"auto"}`)
	d, err := Dispatch(f.opts("claude", "PreCompact", "wf-deny.sh"), payload)
	if err != nil {
		t.Fatal(err)
	}
	if want := (map[string]any{"decision": "block", "reason": "checkpoint first"}); !d.Deny || !reflect.DeepEqual(decode(t, d.Stdout), want) {
		t.Errorf("a check that says no stops the compaction: %+v %s", d, d.Stdout)
	}
	if d := f.dispatch(f.opts("claude", "PreCompact", "allow.sh"), payload); d.Deny || len(d.Stdout) != 0 {
		t.Errorf("a check that passes lets the compaction go on: %+v", d)
	}
	if _, err := Dispatch(f.opts("codex", "PreCompact", "allow.sh"), []byte(`{"session_id":"s"}`)); err == nil {
		t.Error("a harness without the event still refuses it")
	}
}

func TestIndexTimeInMilliseconds(t *testing.T) {
	for time, window := range map[string]string{`"timeout_ms":300,"timeout_s":30`: "300ms", `"timeout_ms":700`: "700ms"} {
		f := newFixture(t)
		f.write("scripts/hooks/trig.sh", "exec sleep 20\n")
		f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"hard","event":"PreToolUse","matcher":"Bash","members":[{"guard":"trig","script":"scripts/hooks/trig.sh",`+time+`}]}]}`)
		if d := f.dispatch(f.opts("claude", "PreToolUse"), bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "within its "+window+" window") {
			t.Errorf("%s: %+v %s", time, d.Deny, d.Stderr)
		}
	}
}
