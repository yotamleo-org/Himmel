package phimark

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

// Each call is run through the script and through Go in fresh homes; the answer
// and whether the session was marked must agree.
func TestSameMarkAsScript(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	script, err := filepath.Abs("../../../../scripts/hooks/phi-read-mark.sh")
	if err != nil {
		t.Fatal(err)
	}
	marked := 0
	for _, call := range []struct {
		tool string
		args map[string]string
	}{
		{"Read", map[string]string{"file_path": "open/a.txt"}},
		{"Read", map[string]string{"file_path": "private/b.txt"}},
		{"Read", map[string]string{"file_path": "through/c.txt"}},
		{"Grep", map[string]string{"pattern": "x"}},
		{"Grep", map[string]string{"pattern": "x", "path": "open"}},
		{"Glob", map[string]string{"pattern": "*.txt", "path": "private"}},
		{"Bash", map[string]string{"command": "ls -la"}},
		{"Bash", map[string]string{"command": "cat open/a.txt"}},
		{"Bash", map[string]string{"command": "cat 'private/b.txt'"}},
		{"Bash", map[string]string{"command": "head through/c.txt | wc -l"}},
		{"Bash", map[string]string{"command": "echo $'x'"}},
		{"Bash", map[string]string{"command": "rm -f open/a.txt"}},
		{"Edit", map[string]string{"file_path": "private/b.txt"}},
	} {
		raw, err := json.Marshal(map[string]any{"tool_name": call.tool, "session_id": "s-1", "tool_input": call.args})
		if err != nil {
			t.Fatal(err)
		}
		c := scripttest.Case{Input: string(raw)}
		handed := false
		inGo := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata", Check: func(in guards.Input) (guards.Decision, error) {
			d, err := Check(in)
			handed = errors.Is(err, guards.ErrNoAnswer)
			if _, stat := os.Stat(filepath.Dir(in.Dir) + "/house/.himmel/phi-taint/s-1"); stat == nil {
				d.Stdout, d.Message = "", d.Message+"marked"
			}
			return d, err
		}})
		got := inGo.Go(c)
		if handed {
			continue
		}
		bash := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata"})
		want := bash.Shell(t, c, time.Minute)
		if bash.Marked("house/.himmel/phi-taint/s-1") {
			want.Message += "marked"
			marked++
		}
		want.Silent, got.Silent = false, false
		if want != got {
			t.Errorf("%s %v: answers differ\n script %+v\n go     %+v", call.tool, call.args, want, got)
		}
	}
	if marked == 0 {
		t.Error("no case was marked")
	}
}

// A list folder named "." is not proven absent in a folder that cannot be entered.
func TestWorkingFolderThatCannotBeEntered(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root enters every folder")
	}
	dir := t.TempDir()
	if err := os.Chmod(dir, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })
	c := &call{input: guards.Input{Dir: dir}}
	if c.provable(".") {
		t.Error("the missing list was trusted")
	}
}
