package peermark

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
	script, err := filepath.Abs("../../../../scripts/hooks/peer-taint-mark.sh")
	if err != nil {
		t.Fatal(err)
	}
	const marker = "<<<PEER-UNTRUSTED nonce=0123456789abcdef mac=0123456789abcdef>>>"
	world := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: Check, Runner: true})
	for _, tc := range []struct {
		layout, tool, session, text string
		handed                      bool
	}{
		{"none", "Bash", "s-1", marker, false},
		{"nokey", "Bash", "s-1", marker, false},
		{"bridge", "Bash", "s-1", "plain text", false},
		{"bridge", "Read", "bad session", "plain text", false},
		{"bridge", "Bash", "s-1", "<<<PEER-TRUSTED", false},
		{"bridge", "Bash", "s-1", marker, true},
		{"bridge", "Bash", "s-1", "x<<<PEER-UNTRUSTED", true},
		{"bridge", "Bash", "bad session", marker, true},
		{"bridge", "mcp__t3-code__t3_thread_read", "s-1", marker, true},
		{"link", "Bash", "s-1", marker, true},
	} {
		c := scripttest.Case{Layout: tc.layout, Input: `{"tool_name":"` + tc.tool + `","session_id":"` + tc.session + `","tool_response":"` + tc.text + `"}`}
		t.Run(tc.layout+" "+tc.tool+" "+tc.text, func(t *testing.T) {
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

func TestUncertainCallsGoToTheScript(t *testing.T) {
	for _, in := range []guards.Input{
		{Payload: []byte("<<<PEER\x00-UNTRUSTED")},
		{Env: []string{"HOME=relative"}},
	} {
		if _, err := Check(in); !errors.Is(err, guards.ErrNoAnswer) {
			t.Errorf("%q %v: answered", in.Payload, in.Env)
		}
	}
}
