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
	type call struct {
		tool string
		args map[string]string
	}
	calls := []call{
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
		{"Read", map[string]string{"file_path": "../spaced/d.txt"}},
		{"Read", map[string]string{"file_path": "private/../open/a.txt"}},
		{"Read", map[string]string{"file_path": "gone/a.txt"}},
		{"Read", nil},
		{"NotebookRead", map[string]string{"notebook_path": "private/n.ipynb"}},
		{"Grep", map[string]string{"pattern": "x", "path": "through"}},
		{"Glob", map[string]string{"pattern": scripttest.RootMark + "/spaced/*.txt", "path": "open"}},
		{"Glob", map[string]string{"pattern": scripttest.RootMark + "/listed/**/x", "path": "open"}},
		{"Monitor", map[string]string{"command": "tail -f private/b.txt"}},
		{"Bash", map[string]string{"command": "cat " + scripttest.RootMark + "/spaced/d.txt"}},
		{"Bash", map[string]string{"command": "cat --in=" + scripttest.RootMark + "/listed/c.txt"}},
		{"Bash", map[string]string{"command": "cat pri\\\nvate/b.txt"}},
		{"Bash", map[string]string{"command": "cat \"private\"/b.txt"}},
		{"Bash", map[string]string{"command": "echo don\\'t; cat private/b.txt"}},
		{"Bash", map[string]string{"command": "echo \"$(cat private/b.txt)\""}},
		{"Bash", map[string]string{"command": "cat ~/.config/himmel/phi/phi-roots"}},
		{"Bash", map[string]string{"command": "mv open/a.txt open/z.txt"}},
		{"Bash", map[string]string{"command": "rm -rf " + scripttest.RootMark + "/listed"}},
		{"Bash", map[string]string{"command": "cat private/*.txt"}},
		{"Bash", map[string]string{"command": "caf\u00e9 \u2003private/b.txt"}},
		{"Bash", map[string]string{"command": "git status && echo done"}},
		{"Bash", map[string]string{"command": ""}},
	}
	marked, answered := 0, 0
	languages := []map[string]string{{"LANG": ""}, {"LANG": "", "LC_CTYPE": "C.UTF-8"}, {"LANG": "C.UTF-8"}}
	for i := range len(calls) * len(languages) {
		call, env := calls[i/len(languages)], languages[i%len(languages)]
		raw, err := json.Marshal(map[string]any{"tool_name": call.tool, "session_id": "s-1", "tool_input": call.args})
		if err != nil {
			t.Fatal(err)
		}
		c := scripttest.Case{Input: string(raw), Env: env}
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
		answered++
		bash := scripttest.NewWorld(t, scripttest.Suite{Script: script, Data: "testdata"})
		want := bash.Shell(t, c, time.Minute)
		if bash.Marked("house/.himmel/phi-taint/s-1") {
			want.Message += "marked"
			marked++
		}
		if want.Silent {
			t.Errorf("%s %v %v: the script gave no answer", call.tool, call.args, env)
		}
		if want != got {
			t.Errorf("%s %v %v: answers differ\n script %+v\n go     %+v", call.tool, call.args, env, want, got)
		}
	}
	t.Logf("%d calls: %d answered in Go, %d marked", len(calls)*len(languages), answered, marked)
	if marked < 30 || answered-marked < 10 {
		t.Errorf("%d calls answered in Go, %d marked", answered, marked)
	}
}

// The script's to read: a list with a rare blank, as which blanks end a line
// differs per system, unless another line already gives the mark; and a link to
// a folder whose name ends in a line break, which the script's shell cuts off, as
// it does in the name of a tool and in the start of a pattern.
func TestNoAnswerForRareBlanks(t *testing.T) {
	for _, c := range []struct {
		layout, tool, file string
		handed             bool
	}{
		{"oddblank", "Read", "blank\u00a0/d.txt", true},
		{"oddblank", "Read", "work/open/a.txt", true},
		{"oddblank", "Read", "listed/c.txt", false},
		{"newline", "Read", "work/alias", true},
		{"newline", `Read\n`, "marked/.salus", true},
		{"newline", "Glob", `marked\n*`, true},
		{"newline", "Read", "work/open/a.txt", false},
	} {
		for _, lang := range []string{"", "C.UTF-8"} {
			handed := false
			w := scripttest.NewWorld(t, scripttest.Suite{Data: "testdata", Check: func(in guards.Input) (guards.Decision, error) {
				d, err := Check(in)
				handed = errors.Is(err, guards.ErrNoAnswer)
				return d, err
			}})
			input := `{"tool_name":"` + c.tool + `","session_id":"s-1","tool_input":{"path":"` + scripttest.RootMark + `/work/open","file_path":"` + scripttest.RootMark + "/" + c.file + `","pattern":"` + scripttest.RootMark + "/" + c.file + `"}}`
			w.Go(scripttest.Case{Input: input, Layout: c.layout, Env: map[string]string{"LANG": lang}})
			if handed != c.handed {
				t.Errorf("%s %q with LANG=%q: handed to the script = %v", c.tool, c.file, lang, handed)
			}
		}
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
