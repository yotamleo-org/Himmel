package dispatch

import "testing"

func TestOnlyACallBeforeAToolIsRewritten(t *testing.T) {
	const loop = "for f in one two; do cat $f; done"
	for event, rewritten := range map[string]bool{"PreToolUse": true, "PostToolUse": false, "PostToolUseFailure": false, "PermissionRequest": false} {
		r := &run{
			opts:     Options{Event: event},
			envNames: map[string]bool{},
			call:     Call{Tool: "Bash", Command: loop, Member: []byte(`{"tool_input":{"command":"` + loop + `"}}`)},
		}
		r.unroll()
		if got := r.call.Command != loop; got != rewritten {
			t.Errorf("%s: rewritten %v, want %v (%q)", event, got, rewritten, r.call.Command)
		}
	}
}
