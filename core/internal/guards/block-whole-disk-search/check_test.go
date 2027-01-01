package wholedisk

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
	for _, command := range []string{"git status", "printf hello", "printf finder directory", ""} {
		t.Run(command, func(t *testing.T) {
			c := scripttest.Case{Tool: "Bash", Input: command}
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

func TestPossibleSearchGoesToBash(t *testing.T) {
	world := testWorld(t)
	for _, command := range []string{
		"find fixture -name note.txt",
		"/usr/bin/grep note fixture.txt",
		"du -sh fixture",
		"rg note fixture",
		"tree -L 1 fixture",
		"RG note fixture",
		"printf Kfind",
	} {
		t.Run(command, func(t *testing.T) {
			got := world.Go(scripttest.Case{Tool: "Bash", Input: command})
			if got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted search sent to Bash, got %+v", got)
			}
		})
	}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-whole-disk-search.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
