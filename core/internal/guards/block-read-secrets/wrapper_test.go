package readsecrets

import (
	"errors"
	"path/filepath"
	"testing"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

// The script judges such a command without the wrapper's words; Go does not.
func TestNoAnswerForTheOutputWrapper(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/block-read-secrets.sh")
	if err != nil {
		t.Fatal(err)
	}
	var got error
	s := scripttest.Suite{Script: script, Data: "../block-destructive-commands/testdata", Check: func(in guards.Input) (guards.Decision, error) {
		d, err := Check(in)
		got = err
		return d, err
	}}
	w := scripttest.NewWorld(t, s)
	for _, cmd := range []string{"rtk ls", "rtk proxy git status", `bash -c $'\x72tk ls'`} {
		got = nil
		if answer := w.Go(scripttest.Case{Tool: "Bash", Command: &cmd}); !errors.Is(got, guards.ErrNoAnswer) {
			t.Errorf("%q: Go answered %+v, err %v", cmd, answer, got)
		}
	}
}
