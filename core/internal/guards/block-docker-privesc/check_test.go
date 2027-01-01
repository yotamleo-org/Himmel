package dockerprivesc

import (
	"errors"
	"path/filepath"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

func TestSameAnswerAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/block-docker-privesc.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	w := scripttest.NewWorld(t, s)
	answered := 0
	for _, text := range []string{
		"ls -la",
		"git log --oneline -5",
		"docker ps",
		"docker run --privileged x",
		"dock''er run -v /etc:/x img",
		"podman run -v $PWD:/x img",
		"",
	} {
		c := scripttest.Case{Tool: "Bash", Command: &text}
		handed := false
		s.Check = func(in guards.Input) (guards.Decision, error) {
			d, err := Check(in)
			handed = errors.Is(err, guards.ErrNoAnswer)
			return d, err
		}
		got := scripttest.NewWorld(t, s).Go(c)
		if handed {
			continue
		}
		answered++
		want := w.Shell(t, c, time.Minute)
		if want != got {
			t.Errorf("%q: answers differ\n script %+v\n go     %+v", text, want, got)
		}
	}
	if answered == 0 {
		t.Error("no case was answered in Go")
	}
}

func TestNoAnswerForSpecialBlanks(t *testing.T) {
	script, err := filepath.Abs("../../../../scripts/hooks/block-docker-privesc.sh")
	if err != nil {
		t.Fatal(err)
	}
	s := scripttest.Suite{Script: script, Data: "testdata", Check: Check}
	handed := false
	s.Check = func(in guards.Input) (guards.Decision, error) {
		d, err := Check(in)
		handed = errors.Is(err, guards.ErrNoAnswer)
		return d, err
	}
	w := scripttest.NewWorld(t, s)
	for _, tool := range []string{"Bash", "PowerShell"} {
		for _, blank := range []string{" ", "\v", "\f", "\u0085", "\u00a0", "\u1680", "\u2000", "\u2003", "\u2007", "\u200a", "\u2028", "\u2029", "\u202f", "\u205f", "\u3000"} {
			text := "ls" + blank + "x"
			w.Go(scripttest.Case{Tool: tool, Command: &text})
			if handed != (blank != " ") {
				t.Errorf("%s %q: handed to the script = %v", tool, text, handed)
			}
		}
	}
}
