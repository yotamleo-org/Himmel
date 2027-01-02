package agentnative

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-agent-native-egress.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		layout, tool, command string
		handed                bool
	}{
		{"plain", "Bash", "ls docs", false},
		{"plain", "Bash", "echo agent native, higgs field", false},
		{"plain", "mcp__other__x", "ls", false},
		{"plain", "Bash", "higgsfield generate", true},
		{"plain", "Bash", "HiggsField generate", true},
		{"plain", "Bash", "echo agent_Native", true},
		{"plain", "mcp__plugin_agent-native-dispatch__x", "ls", true},
		{"plain", "Bash", "echo a < b", true},
	} {
		t.Run(tc.layout+" "+tc.tool+" "+tc.command, func(t *testing.T) {
			payload, err := json.Marshal(map[string]any{"session_id": "s-1", "tool_name": tc.tool, "tool_input": map[string]string{"command": tc.command}})
			if err != nil {
				t.Fatal(err)
			}
			c := scripttest.Case{Layout: tc.layout, Input: string(payload)}
			got := world.Go(c)
			if handed := strings.Contains(got.Message, guards.ErrNoAnswer.Error()); handed != tc.handed {
				t.Fatalf("handed back %v, wanted %v: %+v", handed, tc.handed, got)
			}
			if tc.handed {
				return
			}
			if want := world.Shell(t, c, time.Minute); got != want || want != (scripttest.Answer{}) {
				t.Fatalf("Go %+v, script %+v", got, want)
			}
		})
	}
}
