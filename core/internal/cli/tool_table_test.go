package cli

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const toolTablePath = "scripts/hooks/lib/harness-tool-map.json"

// The program's own copy of the tool table counts only when it is the checkout's,
// else the call gets the same answer as today's runner.
func TestToolNamesGetTheSameAnswerAsTodaysRunner(t *testing.T) {
	own, err := os.ReadFile(filepath.Join("..", "dispatch", "harness-tool-map.json"))
	if err != nil {
		t.Fatal(err)
	}
	more := bytes.Replace(own, []byte(`"tools": {`), []byte(`"tools": { "extra_tool": { "claude": "Bash", "allow": ["command"] },`), 1)
	if bytes.Equal(more, own) {
		t.Fatal("no place for a further name")
	}
	for _, c := range []struct {
		label string
		table []byte
		tool  string
		rc    int
	}{
		{"equal tables, a translated name", own, "run_terminal_command", 0},
		{"equal tables, Bash", own, "Bash", 0},
		{"a name only the checkout has", more, "extra_tool", 44},
		{"unequal tables, a name both have", more, "run_terminal_command", 44},
		{"unequal tables, a server's tool", more, "t3-code__ask", 44},
		{"unequal tables, Bash", more, "Bash", 0},
		{"unequal tables, a name neither has", more, "other_tool", 0},
		{"a table today's runner can't use, Bash", []byte("{"), "Bash", 44},
	} {
		tr := newTrial(t, map[string]string{"quiet": "exit 0\n", "still": "exit 0\n"})
		tr.write(filepath.Join(tr.dir, toolTablePath), string(c.table))
		tr.git("add", ".")
		tr.git("commit", "-qm", "table", "--allow-empty")
		recorded(tr)
		for _, names := range [][]string{{"quiet"}, {"quiet", "still"}} {
			var checks, want []string
			for _, name := range names {
				checks = append(checks, check(name))
				want = append(want, "ran "+name+".sh")
			}
			want = append(want, "allow")
			if c.rc != 0 {
				want = nil
			}
			report := filepath.Join(t.TempDir(), "report")
			cmd := tr.command("PreToolUse", tr.index("PreToolUse", checks...), report)
			cmd.Stdin = strings.NewReader(strings.Replace(payload("PreToolUse"), `"tool_name":"Bash"`, `"tool_name":"`+c.tool+`"`, 1))
			tr.want(c.label+", "+strings.Join(names, " and "), tr.finish(cmd, report), c.rc, want...)
		}
	}
}
