package rogueschedule

import (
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
	world := testWorld(t)
	for _, c := range []scripttest.Case{
		{Name: "unrelated", Tool: "Bash", Input: "git status"},
		{Name: "ordinary desktop locale", Tool: "Bash", Input: "git status", Env: map[string]string{"LANG": "en_US.UTF-8"}},
		{Name: "scheduler only", Tool: "Bash", Input: "crontab -l"},
		{Name: "Claude only", Tool: "Bash", Input: "claude --version"},
		{Name: "empty", Tool: "Bash"},
	} {
		t.Run(c.Name, func(t *testing.T) {
			want := world.Shell(t, c, time.Minute)
			if want != (scripttest.Answer{}) {
				t.Fatalf("script gave a decision: %+v", want)
			}
			if got := world.Go(c); got != want {
				t.Fatalf("script %+v, Go %+v", want, got)
			}
		})
	}
}

func TestPossibleScheduleGoesToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{"CRONTAB CLAUDE", "at now claude", "register-scheduledtask CLAUDE", "schtasks /create claude.exe", "printf café"} {
		t.Run(command, func(t *testing.T) {
			got := world.Go(scripttest.Case{Tool: "Bash", Input: command})
			if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted Bash to check command, got %+v", got)
			}
		})
	}
}

func TestUncertainCallsGoToBash(t *testing.T) {
	world := testWorld(t)
	for _, c := range []scripttest.Case{
		{Name: "other tool", Tool: "PowerShell", Input: "git status"},
		{Name: "command is false", Input: `{"tool_name":"Bash","tool_input":{"command":false}}`},
		{Name: "missing tools", Tool: "Bash", Input: "git status", Env: map[string]string{"PATH": "@ROOT@/tmp"}},
	} {
		t.Run(c.Name, func(t *testing.T) {
			got := world.Go(c)
			if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted Bash to check command, got %+v", got)
			}
		})
	}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-rogue-claude-schedule.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
