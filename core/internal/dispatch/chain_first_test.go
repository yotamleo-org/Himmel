package dispatch

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const leavesMark = "echo ran >>\"$HOME/ran\"\n"

func (f *fixture) ran() bool {
	_, err := os.Stat(filepath.Join(f.project, "ran"))
	return err == nil
}

func eventCall(event, tool string) []byte {
	b, _ := json.Marshal(map[string]any{"hook_event_name": event, "tool_name": tool, "tool_input": map[string]any{"command": "ls"}})
	return b
}

// No check of a damaged chain runs, wherever the changed one stands in it.
func TestDamagedChainRunsNothing(t *testing.T) {
	for _, event := range []string{"PreToolUse", "Stop"} {
		f := newFixture(t)
		f.write("scripts/hooks/first.sh", leavesMark)
		f.write("scripts/hooks/later.sh", "exit 0\n")
		o := f.opts("claude", event, "first.sh", "later.sh")
		f.write("scripts/hooks/later.sh", "exit 0 # changed\n")
		d := f.dispatch(o, eventCall(event, "Bash"))
		if f.ran() {
			t.Errorf("%s: a check of a damaged chain ran", event)
		}
		if d.Deny != (event == "PreToolUse") || !strings.Contains(d.Stderr, "later.sh") {
			t.Errorf("%s: %+v", event, d)
		}
		if event == "PreToolUse" && d.Event.DenyMember != "later.sh" {
			t.Errorf("the refusing check is %q", d.Event.DenyMember)
		}
		if event == "Stop" && !strings.Contains(d.Stderr, "none of the chain's checks was run") {
			t.Errorf("Stop says nothing of the checks it left out: %s", d.Stderr)
		}
	}
}

func TestDamagedGroupStopsTheOtherGroups(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/allow.sh", leavesMark)
	f.write("registry/guards.index.json", `{"format":1,"groups":[
	 {"id":"a","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"}]},
	 {"id":"b","event":"PreToolUse","members":[{"guard":"ctx-a","script":"scripts/hooks/ctx-a.sh"}]}]}`)
	o := f.opts("claude", "PreToolUse")
	f.write("scripts/hooks/ctx-a.sh", "exit 0 # changed\n")
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || f.ran() {
		t.Errorf("ran=%v %+v", f.ran(), d)
	}
}

// A check this call would not start is still a member of the chain.
func TestDamagedMemberWithoutItsTriggerStillRefuses(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/guardrails/guards.json", strings.Replace(registryJSON, `"id": "trig"`, `"id":"trig","trigger":"^rm "`, 1))
	f.write("scripts/hooks/allow.sh", leavesMark)
	f.write("registry/guards.index.json", `{"format":1,"groups":[{"id":"t","event":"PreToolUse","members":[{"guard":"allow","script":"scripts/hooks/allow.sh"},{"guard":"trig","script":"scripts/hooks/trig.sh","trigger":"^rm "}]}]}`)
	o := f.opts("claude", "PreToolUse")
	f.write("scripts/hooks/trig.sh", "exit 0 # changed\n")
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || f.ran() {
		t.Errorf("ran=%v %+v", f.ran(), d)
	}
}

// The watchdog's exception stays: its drift does not damage the chain.
func TestChangedWatchdogDoesNotStopTheChain(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/first.sh", leavesMark)
	f.write("scripts/hooks/auto-arm-on-cap.sh", "exit 0\n")
	o := f.opts("claude", "PreToolUse", "first.sh", "auto-arm-on-cap.sh")
	f.write("scripts/hooks/auto-arm-on-cap.sh", "exit 0 # changed\n")
	d := f.dispatch(o, bashCall("ls"))
	if d.Deny || !f.ran() || !strings.Contains(d.Stderr, "auto-arm-on-cap.sh was NOT run") {
		t.Errorf("ran=%v %+v", f.ran(), d)
	}
}

// The look before the first check does not replace the look before each run.
func TestMemberChangedByAnEarlierOneIsRefused(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/first.sh", "echo 'echo ran >>\"$HOME/ran\"' >\"$CLAUDE_PROJECT_DIR/scripts/hooks/later.sh\"\n")
	f.write("scripts/hooks/later.sh", "exit 0\n")
	f.env = append(f.env, "CLAUDE_PROJECT_DIR="+f.project)
	d := f.dispatch(f.opts("claude", "PreToolUse", "first.sh", "later.sh"), bashCall("ls"))
	if !d.Deny || f.ran() {
		t.Errorf("ran=%v %+v", f.ran(), d)
	}
}

func TestChangedHelperBehindASecondVariableRefuses(t *testing.T) {
	f := newFixture(t)
	f.write("scripts/hooks/second.sh", "here=\"$(cd \"$(dirname \"$0\")\" && pwd)\"\nlib=\"$(cd \"$here/../lib\" && pwd)\"\nbash \"$lib/helper.sh\"\n")
	f.write("scripts/lib/helper.sh", "exit 0\n")
	o := f.opts("claude", "PreToolUse", "second.sh")
	if d := f.dispatch(o, bashCall("ls")); d.Deny {
		t.Fatalf("unchanged: %s", d.Stderr)
	}
	f.write("scripts/lib/helper.sh", "exit 0 # changed\n")
	if d := f.dispatch(o, bashCall("ls")); !d.Deny || !strings.Contains(d.Stderr, "scripts/lib/helper.sh") {
		t.Errorf("%+v", d)
	}
}
