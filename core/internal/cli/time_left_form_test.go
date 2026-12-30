package cli

import (
	"errors"
	"testing"
)

func TestTimeLeftIsNeededByTheReportFormOnly(t *testing.T) {
	env := []string{"CLAUDE_PROJECT_DIR=/p"}
	for _, event := range []string{"PreToolUse", "PermissionRequest", "UserPromptSubmit"} {
		args := []string{"--harness", "claude", "--event", event, "--index", "/p/index.json"}
		if _, err := parseHook(args, env, t.TempDir()); err != nil {
			t.Errorf("%s without --report: %v", event, err)
		}
		if _, err := parseHook(append(args, "--report", "/p/report"), env, t.TempDir()); !errors.Is(err, errTimeLeft) {
			t.Errorf("%s with --report: %v, want the missing time number", event, err)
		}
	}
}
