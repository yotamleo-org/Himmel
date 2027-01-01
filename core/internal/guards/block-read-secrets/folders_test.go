package readsecrets

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
)

// The script runs for every row, and the row says which answer it must give and
// whether Go gives one too. Go never has an answer where the script refuses. The
// last two rows bring a remembered glob as the script writes it, with one
// harmless folder only: a first reading does not believe it, a nested one does.
func TestLargeFoldersAndLongCommands(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := build(t)
	many := w.root + "/many"
	cases := scripttest.ManyFolders(t, many, w.home+"/.himmel/secrets")

	glob := many + "/linked/*/"
	entry, err := exec.Command("/bin/bash", "-c", `cd "$1" || exit 1; g=($2); IFS=' '; sum=$(printf '%s' "${g[*]}" | cksum)
printf '\002%s|%s|%s\003%s\003' "$PWD" "$2" "$sum" "$3"`, "-", w.work, glob, many+"/linked/run-1/").Output()
	if err != nil {
		t.Fatal(err)
	}
	memo := "RS_GLOB_MEMO=" + string(entry)
	cases = append(cases,
		scripttest.FolderCase{Command: "grep -r x " + glob, Env: []string{memo}, Refuse: true},
		scripttest.FolderCase{Command: "grep -r x " + glob, Env: []string{memo, "GUARD_UNWRAP_DEPTH=1", "GUARD_EXPANSION_DEPTH=1", "RS_UNROLL_DEPTH=1"}},
	)

	if made, err := os.ReadDir(filepath.Join(many, "clean")); err != nil || len(made) != 2000 {
		t.Fatalf("the folder holds %d entries, %v", len(made), err)
	}
	for _, c := range cases {
		t.Run("", func(t *testing.T) {
			t.Parallel()
			at := w
			if c.Dir != "" {
				at.work = c.Dir
			}
			at.env = c.Env
			p := bash(c.Command)
			code, out, said := at.script(t, p)
			want := 0
			if c.Refuse {
				want = 2
			}
			if code != want || out != "" || (said != "") != c.Refuse {
				t.Errorf("%.200q: the script says %d %q %q, want %d", c.Command, code, out, said, want)
			}
			d, err := Check(at.input(p))
			if err != nil && !errors.Is(err, guards.ErrNoAnswer) || d.Refuse || d.Message != "" || (err == nil) != c.InGo {
				t.Errorf("%.200q: Go says %+v %v, want an answer %v", c.Command, d, err, c.InGo)
			}
			t.Logf("script %d, answered in Go %v: %.120q", code, err == nil, c.Command)
		})
	}
}

func TestNoAnswerInsideASecretFolder(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := build(t)
	w.work = w.home + "/.ssh"
	if err := os.WriteFile(w.work+"/plain", []byte("x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []string{"cat plain", "cat ./plain", "head -n 3 plain"} {
		if code, _, _ := w.script(t, bash(c)); code != 2 {
			t.Errorf("%q: the script says %d, want 2", c, code)
		}
		if _, err := Check(w.input(bash(c))); !errors.Is(err, guards.ErrNoAnswer) {
			t.Errorf("%q: Go allows what the script refuses", c)
		}
	}
}

func TestNoAnswerForASearchOverALoginFolder(t *testing.T) {
	w := build(t)
	for _, d := range []string{"/home/.claude/projects", "/home/.grok", "/work/moved/notes"} {
		if err := os.MkdirAll(w.root+d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	search := func(path string) string {
		return `{"tool_name":"Grep","tool_input":{"pattern":"x","path":"` + path + `"}}`
	}
	answers := func(payload string, want bool) {
		t.Helper()
		d, err := Check(w.input(payload))
		if err != nil && !errors.Is(err, guards.ErrNoAnswer) || d.Refuse || d.Message != "" || len(d.Stdout) > 0 || (err == nil) != want {
			t.Errorf("%s: Go says %+v %v, want an answer %v", payload, d, err, want)
		}
	}
	answers(search("moved"), true)
	answers(bash("grep -rn x moved"), true)
	w.env = []string{"CODEX_HOME=" + w.work + "/moved"}
	for _, p := range []string{bash("grep -rn x ~/.claude"), bash("rg x ~/.grok"), bash("cd ~/.claude && grep -rn x"), bash("grep -rn x moved"), search(w.home + "/.claude"), search("moved")} {
		answers(p, false)
	}
	w.env = []string{"CODEX_HOME=moved"}
	answers(search("moved"), false)
	for _, p := range []string{bash("grep -rn x docs"), bash("grep -rn x ~/.claude/projects"), bash("ls ~/.claude"), search("docs"), search("moved/notes")} {
		answers(p, true)
	}
	answers(`{"tool_name":"Grep","tool_input":{"path":"docs","glob":"*.md"}}`, true)
	answers(`{"tool_name":"Grep","tool_input":{"path":"docs","glob":"a\u0001b"}}`, false)
	in := w.input(search(""))
	in.Dir = w.work + "/moved"
	if _, err := Check(in); !errors.Is(err, guards.ErrNoAnswer) {
		t.Errorf("a search without a path from a login folder: err = %v, want no answer", err)
	}
}

func TestNoAnswerForALoginTokenReachedIndirectly(t *testing.T) {
	w := build(t)
	for _, f := range []string{"/home/.claude/.credentials.json", "/work/box/agent/auth.json", "/work/box/agent/config.toml", "/work/far/cfg/.grok/auth.json", "/work/t3/userdata/providers/x/auth.json", "/work/calm/a.md", "/work/links/a.md", "/work/deep/off/auth.json"} {
		if err := os.MkdirAll(filepath.Dir(w.root+f), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(w.root+f, []byte("made up"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(w.home+"/.claude", w.work+"/links/way"); err != nil {
		t.Fatal(err)
	}
	search := func(path string) string {
		return `{"tool_name":"Grep","tool_input":{"pattern":"x","path":"` + path + `"}}`
	}
	answers := func(payload string, want bool) {
		t.Helper()
		d, err := Check(w.input(payload))
		if err != nil && !errors.Is(err, guards.ErrNoAnswer) || d.Refuse || d.Message != "" || len(d.Stdout) > 0 || (err == nil) != want {
			t.Errorf("%s: Go says %+v %v, want an answer %v", payload, d, err, want)
		}
	}
	script := func(payload string, want int) {
		t.Helper()
		if testing.Short() {
			return
		}
		if code, out, said := w.script(t, payload); code != want || out != "" || (said != "") != (want == 2) {
			t.Errorf("%s: the script says %d %q, want %d", payload, code, said, want)
		}
	}
	answers(search("links"), false)
	for _, p := range []string{
		search(w.home), search(w.root), search("/"), search("box"), search("box/agent"), search("far/cfg"), search("t3"), search("t3/userdata"),
		bash("grep -rn x ~"), bash("cd ~ && grep -rn x"), bash("rg x box"), bash("git grep --untracked x -- far/cfg"), bash("grep -R x links"),
		bash("ls box/agent | xargs cat"), bash("echo t3 | xargs grep -r x"), bash("find ~ -type f | xargs cat"),
	} {
		answers(p, false)
		script(p, 2)
	}
	for _, p := range []string{search("calm"), bash("grep -rn x calm"), bash("ls calm | xargs cat"), bash("cd calm && grep -rn x"), bash("ls ~"), search("deep/off/none")} {
		answers(p, true)
		script(p, 0)
	}
	w.env = []string{"CODEX_HOME=" + w.work + "/deep/off"}
	answers(search("deep"), false)
	script(search("deep"), 2)
}

func TestNoAnswerAfterGoingIntoASecretFolder(t *testing.T) {
	if testing.Short() {
		t.Skip("runs the script")
	}
	w := build(t)
	for _, f := range []string{"/.ssh/plain", "/.himmel/plain"} {
		if err := os.WriteFile(w.home+f, []byte("x\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(w.home+"/.ssh/sub", 0o700); err != nil {
		t.Fatal(err)
	}
	for link, to := range map[string]string{"way": "/.ssh", "-dash": "/.ssh", "deep": "/.ssh/sub"} {
		if err := os.Symlink(w.home+to, w.work+"/docs/"+link); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("round", w.work+"/docs/round"); err != nil {
		t.Fatal(err)
	}
	for c, want := range map[string]int{
		"cd docs && cd way && cat plain": 2, "cd docs; cd ./way; head -n 3 plain": 2, "cd ~/.himmel && cat plain": 0,
		"cd docs && cd -P deep/.. && cat plain": 2, "cd docs && cd - && ls": 0, "cd docs/round/x && ls": 0,
		"cd docs && cd -- -dash && cat plain": 2,
	} {
		if code, _, _ := w.script(t, bash(c)); code != want {
			t.Errorf("%q: the script says %d, want %d", c, code, want)
		}
		if _, err := Check(w.input(bash(c))); !errors.Is(err, guards.ErrNoAnswer) {
			t.Errorf("%q: Go answers instead of the script", c)
		}
	}
	for _, c := range []string{"cd docs && cat a.txt", "cd docs && cd .. && cat README.md", "cd && ls"} {
		if _, err := Check(w.input(bash(c))); err != nil {
			t.Errorf("%q: Go has no answer: %v", c, err)
		}
	}
}
