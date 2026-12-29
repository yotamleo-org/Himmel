package blockeditlivesettings

import (
	"os/exec"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards/scripttest"
)

/** TestSameAnswerOnReliefs holds Go to the script on commit messages, pattern ends and Python writes, each both ways. */
func TestSameAnswerOnReliefs(t *testing.T) {
	s := suite(t)
	w := scripttest.NewWorld(t, s)
	const named = "about ~/.claude/settings.json\n"
	fenced := "python3 - <<'EOF'\nopen('" + scripttest.RootMark + "/home/.t3/userdata/settings.json', 'w').write('1')\nEOF"
	free := "python3 - <<'EOF'\nopen('/tmp/notes.json', 'w').write('1')\nEOF"
	for _, row := range []struct {
		name, command string
		refuse        bool
	}{
		{"message on stdin", "git commit -F - <<'EOF'\n" + named + "EOF", false},
		{"message file then commit", "cat > msg.txt <<'EOF'\n" + named + "EOF\ngit commit -F msg.txt", false},
		{"expanding delimiter", "git commit -F - <<EOF\n" + named + "EOF", true},
		{"a program beside the message", "git commit -F - <<'EOF'\n" + named + "EOF\nbash x.sh", true},
		{"two message options", "git commit -F - -F x <<'EOF'\n" + named + "EOF", true},
		{"pattern end behind nice", "nice -n 5 grep 'claude$' notes.md", false},
		{"pattern end piped on", "nice -n 5 grep -e 'claude$' notes.md | head", false},
		{"pattern end with a preprocessor", "nice -n 5 rg --pre x 'claude$' notes.md", true},
		{"pattern end piped to a shell", "nice -n 5 grep 'claude$' notes.md | sh", true},
		{"python writes a fenced file", fenced, true},
		{"python writes a scratch file", free, false},
	} {
		if _, err := exec.LookPath("shfmt"); err != nil && strings.HasPrefix(row.name, "message ") {
			continue
		}
		c := scripttest.Case{Name: row.name, Tool: "Bash", Command: &row.command}
		got, want := w.Go(c), w.Shell(t, c, time.Minute)
		if want.Refuse != row.refuse || got != want {
			t.Errorf("%s: refused: script %v, go %v, want %v", row.name, want.Refuse, got.Refuse, row.refuse)
		}
	}
}
