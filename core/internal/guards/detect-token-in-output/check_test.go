package tokenoutput

import (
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
	script, err := filepath.Abs("../../../../scripts/hooks/detect-token-in-output.sh")
	if err != nil {
		t.Fatal(err)
	}
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, c := range []scripttest.Case{
		{Name: "empty"},
		{Name: "command output", Input: `{"tool_name":"Bash","tool_response":"hello world"}`},
		{Name: "read output", Input: `{"tool_name":"Read","tool_response":["readme","ordinary text"]}`},
	} {
		t.Run(c.Name, func(t *testing.T) {
			want := world.Shell(t, c, time.Minute)
			if want != (scripttest.Answer{}) {
				t.Fatal("wanted a silent Bash decision")
			}
			if got := world.Go(c); got != want {
				t.Fatal("wanted the same silent decision from Go")
			}
		})
	}
}

func TestCandidatesAndUncertainPayloadsGoToBash(t *testing.T) {
	for _, tc := range []struct{ name, raw string }{
		{"GitHub placeholder", "gh" + "p_" + strings.Repeat("x", 36)},
		{"GitHub fine-grained placeholder", "git" + "hub_pat_" + strings.Repeat("x", 82)},
		{"Google key placeholder", "AI" + "zaSy" + strings.Repeat("x", 33)},
		{"Google access placeholder", "ya" + "29." + strings.Repeat("x", 24)},
		{"mixed case prefix", "YA" + "29."},
		{"non-ASCII payload", "café"},
		{"NUL", "\x00"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := Check(guards.Input{Payload: []byte(tc.raw)})
			if got != (guards.Decision{}) || !errors.Is(err, guards.ErrNoAnswer) {
				t.Fatal("wanted a silent Bash handoff")
			}
		})
	}
}
