package approvalgrant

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
	script, err := filepath.Abs("../../../../scripts/hooks/approval-grant-check.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		name, layout, marks string
	}{
		{"missing directory", "plain", "missing"},
		{"regular file", "unrelated", "../work/file"},
		{"empty directory", "plain", "../marks"},
		{"unrelated entries", "unrelated", "@ROOT@/marks"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := scripttest.Case{
				Tool: "Bash", Input: "printf hello", Layout: tc.layout,
				Env: map[string]string{"AFK_GRANT_DIR": tc.marks},
			}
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

func TestPossibleGrantGoesToBash(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/approval-grant-check.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check})
	for _, tc := range []struct{ marks, layout string }{
		{"@ROOT@/marks", "possible"},
		{"../linked", "possible"},
		{"../entry/../marks", "physical"},
	} {
		t.Run(tc.marks, func(t *testing.T) {
			c := scripttest.Case{
				Tool: "Bash", Input: "printf hello", Layout: tc.layout,
				Env: map[string]string{"AFK_GRANT_DIR": tc.marks},
			}
			if got := world.Go(c); got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
				t.Fatalf("wanted Bash to check possible grant, got %+v", got)
			}
		})
	}
}
