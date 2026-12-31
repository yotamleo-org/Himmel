package blockeditlivesettings

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"himmel/core/internal/guards"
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

/** TestSameAnswerOnHandedInRule holds Go to the script on the text of a rule handed in, for that one tracked program only. */
func TestSameAnswerOnHandedInRule(t *testing.T) {
	if _, err := exec.LookPath("shfmt"); err != nil {
		t.Skip("needs shfmt")
	}
	s := suite(t)
	dir, check := "", s.Check
	s.Check = func(in guards.Input) (guards.Decision, error) {
		dir = in.Dir
		return check(in)
	}
	w := scripttest.NewWorld(t, s)
	nothing := "true"
	w.Go(scripttest.Case{Tool: "Bash", Command: &nothing, Dir: "main"})
	const folder = "scripts/handover"
	if err := os.MkdirAll(filepath.Join(dir, folder), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"rulings-inbox.sh", "other.sh"} {
		if err := os.WriteFile(filepath.Join(dir, folder, name), []byte("exit 0\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for _, args := range [][]string{{"add", folder}, {"-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "programs"}} {
		cmd := exec.Command("git", args...)
		cmd.Dir, cmd.Env = dir, append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	for name, refuse := range map[string]bool{"rulings-inbox.sh": false, "other.sh": true} {
		command := "bash " + folder + "/" + name + " add --words-file w.txt --line 'never edit .claude/settings.json by hand'"
		c := scripttest.Case{Name: name, Tool: "Bash", Command: &command, Dir: "main"}
		got, want := w.Go(c), w.Shell(t, c, time.Minute)
		if want.Refuse != refuse || got != want {
			t.Errorf("%s: refused: script %v, go %v, want %v", name, want.Refuse, got.Refuse, refuse)
		}
	}
}
