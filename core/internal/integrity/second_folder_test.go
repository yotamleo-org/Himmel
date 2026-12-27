package integrity

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestHelpersThroughASecondFolderVariable(t *testing.T) {
	root := t.TempDir()
	mk := func(rel string) string {
		p := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, nil, 0o644); err != nil {
			t.Fatal(err)
		}
		return p
	}
	lib, top, near := mk("scripts/lib/h.sh"), mk("scripts/lib/top.mjs"), mk("scripts/hooks/n.sh")
	check := mk("scripts/hooks/check.sh")
	const self = "here=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd -P)\"\n"
	for _, c := range []struct {
		name, body string
		want       []string
	}{
		{"a copy", "d=$here\nbash \"$d/n.sh\"", []string{near}},
		{"a copy with a tail", "d=\"$here/../lib\"\nbash \"$d/h.sh\"", []string{lib}},
		{"cd and pwd", "d=\"$(cd \"$here/../lib\" 2>/dev/null && pwd)\" || exit 0\nbash \"$d/h.sh\"", []string{lib}},
		{"cd -P up", "repo=$(cd -P \"$here/../..\" 2>/dev/null && pwd -P) || repo=none\nnode \"${repo}/scripts/lib/top.mjs\"", []string{top}},
		{"dirname", "up=\"$(dirname \"$here\")\"\nbash \"$up/lib/h.sh\"", []string{lib}},
		{"a third", "d=$here\ne=\"$(cd \"$d/..\" && pwd)\"\n\"$e/lib/h.sh\"", []string{lib}},
		{"two values", "d=\"$here/../lib\"\nd=$here\nbash \"$d/n.sh\"", []string{near}},
		{"two values, a name in one", "d=\"$here/../lib\"\nd=\"$here/..\"\nbash \"$d/h.sh\"", []string{lib}},
		{"a message", "d=\"$here/..\"\necho \"bash $d/gone.sh\"", nil},
		{"another folder", "d=\"$HOME/x\"\ne=$d\nbash \"$e/n.sh\"", nil},
		{"a command's answer", "d=\"$(git -C \"$here\" rev-parse --show-toplevel)\"\nbash \"$d/n.sh\"", nil},
		{"grows by itself", "d=$here\nd=$d/..\nbash \"$d/n.sh\"", []string{near}},
	} {
		got := siblingHelpers([]byte(self+c.body+"\n"), check, root, nil)
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: %v, want %v", c.name, got, c.want)
		}
	}
}
