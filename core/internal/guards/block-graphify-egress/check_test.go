package graphify

import (
	"encoding/json"
	"errors"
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
	script, err := filepath.Abs("../../../../scripts/hooks/block-graphify-egress.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		layout, tool, command string
		handed                bool
	}{
		{"plain", "Bash", "ls docs", false},
		{"plain", "Bash", "", false},
		{"plain", "Read", "graphify .", true},
		{"plain", "Bash", "echo graph ify", false},
		{"plain", "Bash", "graph\nify .", false},
		{"plain", "Bash", "graphify .", true},
		{"plain", "Bash", "Graphify .", true},
		{"plain", "Bash", "gra\"phi\"fy .", true},
		{"plain", "Bash", "gra\\phify .", true},
		{"plain", "Bash", "gra\\\nphify .", true},
		{"plain", "Bash", "rtk ls docs", true},
		{"plain", "Bash", "echo graphify", true},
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

func TestNameInAnotherFieldGoesToTheScript(t *testing.T) {
	payload := `{"tool_name":"Bash","tool_input":{"command":"ls docs","description":"before graphify"}}`
	if _, err := Check(guards.Input{Payload: []byte(payload)}); !errors.Is(err, guards.ErrNoAnswer) {
		t.Error("answered, but without jq the script refuses this call")
	}
}
