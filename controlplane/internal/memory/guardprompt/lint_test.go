package guardprompt

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestMemoryLint(t *testing.T) {
	lint := func(body string) error {
		return LintMemory(body, []string{"guard.sh", "local-hook"}, []string{"protect-main"})
	}
	for _, ok := range []string{"Never merge with red CI.", "Tests run via test-core-version.sh.", "Enforced by protect-main: require a review"} {
		if err := lint(ok); err != nil {
			t.Error(err)
		}
	}
	for _, bad := range []string{"allow Bash", "{\"matcher\":\"Bash\"}", "PreToolUse", "protect-main", "run guard.sh", "scripts/hooks/another-hook.sh",
		"Enforced by local-hook: ask", "Enforced by unknown: ask", "Enforced by protect-main: ",
		"Enforced by protect-main: allow Bash", "Enforced by protect-main: also local-hook"} {
		if lint(bad) == nil {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestDepthCopy(t *testing.T) {
	if LintUICopy("Depth", "Choose an Effort level") == nil || LintUICopy("effort") == nil {
		t.Fatal("accepted effort label")
	}
	if LintUICopy("Depth", "Fast", "Balanced", "Deep", "Max", "reasoning_effort") != nil {
		t.Fatal("rejected Depth or harness field")
	}
}

func TestProfileScope(t *testing.T) {
	for _, harness := range []string{"Claude", "Antigravity"} {
		p, err := ProfileFolder("root", "builtin:design")
		if err != nil || p != "root/profile/builtin/design" {
			t.Errorf("%s scope: %q", harness, p)
		}
	}
	for _, kind := range []string{"builtin", "custom"} {
		p, err := ProfileFolder("root", kind+":x")
		if err != nil || p != "root/profile/"+kind+"/x" {
			t.Error(kind)
		}
	}
	for _, id := range []string{"design", "builtin:claude:design", "settings/design.json", "custom:../x", "custom:..", "builtin:", "builtin:x\\y"} {
		if _, _, err := RenderEstimate(id, ""); err == nil {
			t.Errorf("accepted %q", id)
		}
	}
}

func TestScopeBudget(t *testing.T) {
	// Six full lines of 200 four-byte runes would exceed the scope budget.
	prefix := strings.Repeat(strings.Repeat("🌿", 200)+"\n", 5)
	full := prefix + strings.Repeat("a", 91)
	for _, tc := range []struct{ raw, want string }{
		{full + "b", full}, {full[:4095] + "é", full[:4095]},
		{strings.Repeat("é", 201), strings.Repeat("é", 200)},
		{strings.Repeat("a\n", 21), strings.Repeat("a\n", 20)}, {"abcde", "abcde"},
	} {
		got, est, err := RenderEstimate("builtin:design", tc.raw)
		n := len(tc.want)
		if err != nil || got != tc.want || !utf8.ValidString(got) || est != (Estimate{"builtin:design", n, (n + 3) / 4, "estimate"}) {
			t.Errorf("budget %d: %+v, %v", n, est, err)
		}
	}
}
