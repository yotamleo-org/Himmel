package scripttest

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// FolderCase is one call on the tree that ManyFolders makes. InGo says that the
// Go port of block-read-secrets.sh answers it, and not the script.
type FolderCase struct {
	Dir, Command string
	Env          []string
	Refuse, InGo bool
}

// ManyFolders makes folders with 2000 entries and gives the calls on them that
// test-block-read-secrets.sh has under 9580, calls beside them that a port can
// answer, commands with several default values, and the long commands. secrets
// is a folder that no call may read.
func ManyFolders(t testing.TB, root, secrets string) []FolderCase {
	t.Helper()
	folder := func(names ...string) {
		for _, name := range names {
			if err := os.MkdirAll(filepath.Join(root, name), 0o700); err != nil {
				t.Fatal(err)
			}
		}
	}
	file := func(names ...string) {
		for _, name := range names {
			if err := os.WriteFile(filepath.Join(root, name), nil, 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	link := func(to, name string) {
		if err := os.Symlink(to, filepath.Join(root, name)); err != nil {
			t.Fatal(err)
		}
	}
	for _, tree := range []string{"clean", "linked", "named"} {
		for i := range 2000 {
			name := fmt.Sprintf("%s/run-%d", tree, i)
			if i%10 == 0 {
				name = fmt.Sprintf("%s/config-token-%d", tree, i)
			}
			folder(name)
			file(name + "/note.md")
		}
	}
	if err := os.WriteFile(filepath.Join(secrets, "note.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	link(secrets, "linked/run-1500-link")
	folder("named/.aws", "named/run-x.pem", "inner/.himmel/secrets/deep", "inner/.codex/auth.json\n")
	link(root+"/inner/.himmel/secrets", "inner/way")
	file("inner/.himmel/secrets/deep/note.txt", "plain")
	folder("files", "folder/07", "folder/00'q", "word", "link")
	for _, tree := range []string{"files", "folder", "word"} {
		for _, name := range strings.Fields("a%b 01 02 03 04 05 06 08 09 10 11 12") {
			file(tree + "/" + name)
		}
	}
	file("folder/0 odd", "word/07END", "link/>END")
	for _, name := range strings.Fields("f1 f2 f3 f4 f5 f6 z1 z2 z3") {
		file("link/" + name)
	}
	link(root+"/plain", "link/fEND")

	cases := []FolderCase{
		{Command: `grep -rl version ROOT/clean/*/ 2>/dev/null | head -3`},
		{Command: `for f in a b; do grep -l "$f" ROOT/clean/*/note.md; done`},
		{Command: `bash -c 'grep -rl version ROOT/clean/*/'; echo "$HOME"`},
		{Command: `ls -d ROOT/clean/*/*; cat /etc/hostname`},
		{Command: `grep -r x ROOT/linked/*/`, Refuse: true},
		{Command: `cat ROOT/linked/*/note.*`, Refuse: true},
		{Command: `cat ROOT/linked/*/*`, Refuse: true},
		{Command: `for f in a b; do grep "$f" ROOT/linked/*/; done`, Refuse: true},
		{Command: `bash -c 'grep -r x ROOT/linked/*/'`, Refuse: true},
		{Command: `cat ROOT/inner/way/deep/note.txt`, Env: []string{"_CP_REAL=" + root + "/inner/way"}, Refuse: true},
		{Command: `grep -r x ROOT/inner/.codex/*/`, Refuse: true},
		{Command: `grep -r x ROOT/named/*`, Refuse: true},
		{Command: `awk -i inplace '{print}' .env *`, Dir: root + "/link", Refuse: true},
		{Command: `awk -i inplace '{print}' .env ROOT/files/*`},
		{Command: `awk -i inplace '{print}' .env ROOT/folder/*`, Refuse: true},
		{Command: `awk -i inplace '{print}' .env ROOT/word/*`, Refuse: true},

		{Command: `grep -rl version ROOT/clean 2>/dev/null | head -3`, InGo: true},
		{Command: `for f in a b; do grep -l "$f" ROOT/clean/run-1/note.md ROOT/clean/run-2/note.md; done`, InGo: true},
		{Command: `cd ROOT/linked && ls | wc -l && cat run-1499/note.md`, InGo: true},
		{Command: `cat run-1499/note.md`, Dir: root + "/linked", InGo: true},
		{Command: `cat run-1500-link/x`, Dir: root + "/linked", Refuse: true},
		{Command: `grep -r x ROOT/linked/run-1500-link`, Refuse: true},

		{Command: `echo ${A:-a} ${B:-b} ${C:-c} ${D:-d}; cat README.md`},
		{Command: `echo ${A:-a} ${B:-b} ${D:-d}; cat ${C:-ROOT/linked/run-1500-link/x}`, Refuse: true},

		{Command: long(20), InGo: true},
		{Command: long(80)},
		{Command: long(80) + `cat ROOT/linked/run-1500-link/x`, Refuse: true},
	}
	for i := range cases {
		cases[i].Command = strings.ReplaceAll(cases[i].Command, "ROOT", root)
	}
	return cases
}

func long(parts int) string {
	var b strings.Builder
	b.WriteString("cd /; ")
	for i := range parts {
		fmt.Fprintf(&b, "v=$(grep -c x%d list.txt | cut -f3); ", i)
	}
	return b.String()
}
