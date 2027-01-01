package mergecompound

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
	for _, tc := range []struct{ name, command string }{
		{"unrelated", "git status"},
		{"mentions the name", "printf 'merge-on-green'"},
		{"bare relative command", relativeCommand},
		{"bare relative command with options", "\t" + relativeCommand + " --go notes/ready.txt\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := scripttest.Case{Tool: "Bash", Input: tc.command}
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

func TestCompoundAndAnchorChecksGoToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{
		relativeCommand + " --go notes/ready.txt && git status",
		"bash @ROOT@/work/scripts/handover/merge-on-green.sh --go notes/ready.txt",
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
	script, err := filepath.Abs("../../../../scripts/hooks/guard-merge-compound.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
