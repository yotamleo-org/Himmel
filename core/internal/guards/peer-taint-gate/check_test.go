package peergate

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
	script, err := filepath.Abs("../../../../scripts/hooks/peer-taint-gate.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		layout, tool, command string
		handed                bool
	}{
		{"none", "Bash", "ls docs", false},
		{"none", "Read", "", false},
		{"none", "Bash", "cat ~/.himmel/peer-bridge/x", false},
		{"state", "Bash", "ls docs", true},
		{"keys", "Bash", "ls docs", true},
		{"file", "Bash", "ls docs", true},
		{"link", "Bash", "ls docs", true},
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

func TestHomeThatIsNoFullPathGoesToTheScript(t *testing.T) {
	if _, err := Check(guards.Input{Env: []string{"HOME=relative"}}); !errors.Is(err, guards.ErrNoAnswer) {
		t.Error("answered")
	}
}
