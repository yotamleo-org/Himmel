package gitstash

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
		{Name: "status", Tool: "Bash", Input: "git status"},
		{Name: "other Git command", Tool: "Bash", Input: "git log --oneline -5"},
		{Name: "alternate command field", Input: `{"tool_name":"Bash","tool_input":{"cmd":"git diff"}}`},
		{Name: "empty command", Tool: "Bash"},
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

func TestPossibleStashVerbGoesToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{
		"git stash list",
		"git update-ref --stdin",
		"git symbolic-ref --short HEAD",
		"git 'STA'SH list",
		"git sta\\\nsh list",
		"rtk git status",
		"git $subcommand",
		"git\vstatus",
		"printf café",
	} {
		t.Run(command, func(t *testing.T) {
			got := world.Go(scripttest.Case{Tool: "Bash", Input: command})
			if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted Bash to check command, got %+v", got)
			}
		})
	}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-git-stash.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
