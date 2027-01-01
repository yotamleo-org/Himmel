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
		{Name: "PowerShell unrelated", Tool: "PowerShell", Input: "git status"},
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
	for _, c := range []scripttest.Case{
		{Name: "stash", Tool: "Bash", Input: "git stash list"},
		{Name: "update ref", Tool: "Bash", Input: "git update-ref --stdin"},
		{Name: "symbolic ref", Tool: "Bash", Input: "git symbolic-ref --short HEAD"},
		{Name: "quoted", Tool: "Bash", Input: "git 'STA'SH list"},
		{Name: "continued", Tool: "Bash", Input: "git sta\\\nsh list"},
		{Name: "rtk", Tool: "Bash", Input: "rtk git status"},
		{Name: "expansion", Tool: "Bash", Input: "git $subcommand"},
		{Name: "special blank", Tool: "Bash", Input: "git\vstatus"},
		{Name: "non-ASCII", Tool: "Bash", Input: "printf café"},
		{Name: "PowerShell stash", Tool: "PowerShell", Input: "git stash list"},
		{Name: "Bash with pwsh", Tool: "Bash", Input: "pwsh -c 'git stash list'"},
		{Name: "Bash with powershell", Tool: "Bash", Input: "powershell -c 'git stash list'"},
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
	script, err := filepath.Abs("../../../../scripts/hooks/block-git-stash.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
