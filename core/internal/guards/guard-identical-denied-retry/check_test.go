package identicalretry

import (
	"fmt"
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
	for _, tc := range []struct{ name, transcript, command string }{
		{"no transcript", "", "printf hello"},
		{"missing transcript", "@ROOT@/work/missing.jsonl", "printf hello"},
		{"directory", "directory", "printf hello"},
		{"empty command", "denied.jsonl", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := retry(tc.transcript, tc.command)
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

func TestRecordedDenialsGoToBash(t *testing.T) {
	world := testWorld(t)
	for _, transcript := range []string{"denied.jsonl", "empty.jsonl", "entry/../through-link.jsonl"} {
		c := retry(transcript, "printf hello")
		if got := world.Go(c); got.Refuse || !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
			t.Fatalf("%s: wanted Bash to read the transcript, got %+v", transcript, got)
		}
	}
	if testing.Short() {
		return
	}
	if got := world.Shell(t, retry("denied.jsonl", "printf hello"), time.Minute); !got.Refuse || !strings.Contains(got.Message, "already denied 2 times") {
		t.Fatalf("Bash did not refuse the repeated call: %+v", got)
	}
}

func retry(transcript, command string) scripttest.Case {
	return scripttest.Case{
		Input: fmt.Sprintf(`{"tool_name":"Bash","transcript_path":%q,"tool_input":{"command":%q}}`, transcript, command),
		Env:   map[string]string{"AFK_GRANT_DIR": "@ROOT@/missing-grants"},
	}
}

func testWorld(t *testing.T) *scripttest.World {
	t.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/guard-identical-denied-retry.sh")
	if err != nil {
		t.Fatal(err)
	}
	return scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
}
