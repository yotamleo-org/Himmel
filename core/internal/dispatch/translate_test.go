package dispatch

import (
	"strings"
	"testing"
)

func TestForeignToolNamesReachTheChecksTranslated(t *testing.T) {
	f := newFixture(t)
	for _, c := range []struct {
		name, harness, payload string
		deny                   bool
		text                   string
	}{
		{"shell", "claude", `{"hook_event_name":"preToolUse","tool_name":"Shell","tool_input":{"command":"cat .env"}}`, true, "refusing to read a secret file"},
		{"unknown field", "claude", `{"tool_name":"Shell","tool_input":{"command":"ls","extra":1}}`, true, `Shell: tool input key "extra" is not allowed`},
		{"shell pass", "claude", `{"tool_name":"Shell","tool_input":{"command":"ls","cwd":""}}`, false, "core|enforce|ls|Bash|"},
		{"claude tool, unknown field", "claude", `{"tool_name":"Bash","tool_input":{"command":"ls","extra":1}}`, false, "core|enforce|ls|Bash|"},
		{"a harness's own table comes first", "antigravity", `{"tool_name":"read_file","tool_input":{"Path":"/x"}}`, false, ""},
	} {
		d := f.dispatch(f.opts(c.harness, "PreToolUse", "secrets.sh", "env.sh"), []byte(c.payload))
		if d.Deny != c.deny || !strings.Contains(d.Stderr+string(d.Stdout), c.text) {
			t.Errorf("%s: deny=%v stdout %s stderr %q", c.name, d.Deny, d.Stdout, d.Stderr)
		}
	}
}
