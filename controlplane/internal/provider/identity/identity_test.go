package identity

import "testing"

func TestIdentity(t *testing.T) {
	for name, want := range map[string]string{
		"anthropic": "claude", "openai-codex": "codex", "openai-api": "codex",
		"google-antigravity": "antigravity", "openrouter": "openrouter", "coderabbit": "coderabbit",
	} {
		if id, ok := Of(name); id != want || !ok {
			t.Errorf("Of(%q) = %q, %v", name, id, ok)
		}
	}
	for lane, want := range map[string][2]string{
		"native": {"claude", "sign_in"}, "floor": {"claude", "sign_in"}, "api": {"claude", "api_key"},
		"codex-t3": {"codex", "sign_in"}, "openai-api": {"codex", "api_key"},
		"antigravity-t3": {"antigravity", "sign_in"}, "grok-t3": {"grok", "sign_in"},
		"openrouter": {"openrouter", "api_key"}, "coderabbit": {"coderabbit", "sign_in"},
	} {
		if id, access, ok := Lane(lane); id != want[0] || access != want[1] || !ok {
			t.Errorf("Lane(%q) = %q, %q, %v", lane, id, access, ok)
		}
	}
	// Names and lanes are separate closed tables.
	for _, bad := range []string{"", "Anthropic", "unknown", "codex-t3"} {
		if id, ok := Of(bad); id != "" || ok {
			t.Errorf("Of(%q) = %q, %v", bad, id, ok)
		}
	}
	for _, bad := range []string{"", "Native", "unknown", "openai-codex"} {
		if id, access, ok := Lane(bad); id != "" || access != "" || ok {
			t.Errorf("Lane(%q) = %q, %q, %v", bad, id, access, ok)
		}
	}
}
