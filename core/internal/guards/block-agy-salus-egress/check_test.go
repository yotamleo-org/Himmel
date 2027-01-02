package agysalus

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

// Where Go answers, the script must let the same call through without a word.
// The calls name no folder, so that the script refuses whatever it has to judge.
func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-agy-salus-egress.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		tool, command string
		handed        bool
	}{
		{"Bash", "ls -la", false},
		{"Bash", "", false},
		{"Bash", "git status; git pull", false},
		{"Bash", "echo curl", false},
		{"Bash", "git push", true},
		{"Bash", "git \t  push origin", true},
		{"Bash", "git remote  add x y", true},
		{"Bash", "curl\thttps://example.com", true},
		{"Bash", "gh pr create --fill", true},
		{"Read", "ls", true},
		{"", "ls", true},
	} {
		t.Run(tc.tool+" "+tc.command, func(t *testing.T) {
			raw, err := json.Marshal(map[string]any{"session_id": "s-1", "tool_name": tc.tool, "tool_input": map[string]string{"command": tc.command}})
			if err != nil {
				t.Fatal(err)
			}
			c := scripttest.Case{Input: string(raw)}
			got, want := world.Go(c), world.Shell(t, c, time.Minute)
			if handed := strings.Contains(got.Message, guards.ErrNoAnswer.Error()); handed != tc.handed {
				t.Fatalf("handed to the script %v, wanted %v: Go %+v, script %+v", handed, tc.handed, got, want)
			}
			if want.Refuse != tc.handed || !tc.handed && want != (scripttest.Answer{}) {
				t.Fatalf("handed to the script %v, and the script says %+v", tc.handed, want)
			}
		})
	}
}
