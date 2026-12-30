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
	refused := 0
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
		want := w.Shell(t, c, time.Minute)
		if want != got {
			t.Errorf("%q: answers differ\n script %+v\n go     %+v", text, want, got)
		}
		if want.Refuse {
			refused++
		}
	}
	if refused == 0 {
		t.Error("no case was refused")
	}
}
