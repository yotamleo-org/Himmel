package dispatch

import (
	"strings"
	"testing"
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
		{"claude", "PostToolUse", `"tool_name":"Bash","tool_input":{"command":"ls"},"toolInputTruncated":true`, false},
	} {
		d := f.dispatch(f.opts(c.harness, c.event, "allow.sh"), []byte(`{`+c.body+`}`))
		ran := len(d.Event.Members) != 0
		if d.Deny != c.deny || ran == c.deny || strings.Contains(d.Stderr, "truncated") != c.deny {
			t.Errorf("%s %s %s: deny=%v ran=%v stderr=%q", c.harness, c.event, c.body, d.Deny, ran, d.Stderr)
		}
	}
}
