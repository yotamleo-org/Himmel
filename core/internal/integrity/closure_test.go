package integrity

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
)

func TestClosureParityWithNode(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	raw, err := exec.Command("node", "testdata/closure.cjs").Output()
	if err != nil {
		t.Fatal(err)
	}
	type row struct {
		Root       string   `json:"root"`
		File       string   `json:"file"`
		Libs       []string `json:"libs"`
		Unresolved []string `json:"unresolved"`
		Error      bool     `json:"error"`
	}
	sc := bufio.NewScanner(bytes.NewReader(raw))
	sc.Buffer(make([]byte, 1<<20), 1<<24)
	n := 0
	for sc.Scan() {
		var r row
		if err := json.Unmarshal(sc.Bytes(), &r); err != nil {
			t.Fatal(err)
		}
		n++
		got, err := SourcedClosure(r.File, r.Root)
		if (err != nil) != r.Error {
			t.Errorf("%s: error %v, node error %v", r.File, err, r.Error)
			continue
		}
		if got.Libs == nil {
			got.Libs = []string{}
		}
		if got.Unresolved == nil {
			got.Unresolved = []string{}
		}
		if !reflect.DeepEqual(got.Libs, r.Libs) || !reflect.DeepEqual(got.Unresolved, r.Unresolved) {
			t.Errorf("%s:\n core libs %v unresolved %v\n node libs %v unresolved %v", r.File, got.Libs, got.Unresolved, r.Libs, r.Unresolved)
		}
	}
	if err := sc.Err(); err != nil {
		t.Fatal(err)
	}
	t.Logf("closure parity: %d files", n)
	if n < 100 {
		t.Fatalf("only %d rows", n)
	}
}

func TestSourcedClosure(t *testing.T) {
	root := t.TempDir()
	mk := func(rel, body string) string {
		p := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		return p
	}
	lib := mk("scripts/lib/a.sh", "")
	mk("scripts/hooks/b.sh", "")
	mk("scripts/lib/plain", "")
	cases := []struct {
		name       string
		body       string
		libs       []string
		unresolved int
	}{
		{"dirname of $0", `. "$(dirname "$0")/../lib/a.sh"`, []string{lib}, 0},
		{"BASH_SOURCE strip", `source "${BASH_SOURCE%/*}/../lib/a.sh"`, []string{lib}, 0},
		{"project dir", `. "$CLAUDE_PROJECT_DIR/scripts/lib/a.sh"`, []string{lib}, 0},
		{"assigned dir", "DIR=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"\n. \"$DIR/../lib/a.sh\"", []string{lib}, 0},
		{"bare var", "LIB=\"$CLAUDE_PROJECT_DIR/scripts/lib/a.sh\"\nsource $LIB", []string{lib}, 0},
		{"bare var non-sh", "LIB=$CLAUDE_PROJECT_DIR/scripts/lib/plain\nsource $LIB", nil, 1},
		{"relative to root", `. scripts/lib/a.sh`, []string{lib}, 0},
		{"unknown var", `. "$ELSEWHERE/a.sh"`, nil, 1},
		{"missing file", `. "$(dirname "$0")/none.sh"`, nil, 1},
		{"plain file without .sh", `. scripts/lib/plain`, nil, 1},
		{"after then", `if true; then . "$(dirname "$0")/../lib/a.sh"; fi`, []string{lib}, 0},
		{"comment ignored", `# . "$ELSEWHERE/a.sh"`, nil, 0},
		{"positional base is resolved lexically", `. "$1/../lib/a.sh"`, nil, 1},
		{"positional assignment", "DIR=$1\n. \"$DIR/scripts/lib/a.sh\"", []string{lib}, 0},
		{"cd absolute is not self", `. "$(cd /etc && pwd)/a.sh"`, nil, 1},
		{"dot at line end", `echo . `, nil, 0},
		{"source any", `x=1 && foo . "$(dirname "$0")/b.sh"`, []string{filepath.Join(root, "scripts", "hooks", "b.sh")}, 0},
		{"crlf assignment never matches", "LIB=$CLAUDE_PROJECT_DIR/scripts/lib/a.sh\r\nsource $LIB", nil, 1},
		{"depth limit", "A=$B\nB=$C\nC=$D\nD=$E\nE=$F\nF=$A\n. \"$A/a.sh\"", nil, 1},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			file := mk("scripts/hooks/case.sh", c.body)
			got, err := SourcedClosure(file, root)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(got.Libs, c.libs) || len(got.Unresolved) != c.unresolved {
				t.Errorf("libs %v unresolved %v", got.Libs, got.Unresolved)
			}
		})
	}
	if _, err := SourcedClosure(filepath.Join(root, "none.sh"), root); err == nil {
		t.Error("a missing file must error")
	}
}

// Both readers must see a source statement that goes on over the next line.
func TestClosureParityWithNodeOnContinuedSource(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("Node parity requires node on PATH")
	}
	module, err := filepath.Abs("../../../scripts/hooks/hook-integrity.js")
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	write := func(name, body string) string {
		p := filepath.Join(root, name)
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	lib := write("a.sh", "")
	if err := os.Mkdir(filepath.Join(root, "lib dir"), 0o700); err != nil {
		t.Fatal(err)
	}
	spaced := write("lib dir/b.sh", "")
	const self = `"$(dirname "$0")/a.sh"`
	cases := []struct {
		name, body string
		libs       []string
		unresolved bool
	}{
		{"name on the next line", "source \\\n  " + self, []string{lib}, false},
		{"dot, name on the next line", ". \\\n" + self, []string{lib}, false},
		{"no space before the break", "source\\\n " + self, []string{lib}, false},
		{"two breaks", "true && \\\nsource \\\n \\\n" + self, []string{lib}, false},
		{"after a trailing comment", "x=1 # note \\\nsource \\\n" + self, []string{lib}, false},
		{"unknown name on the next line", "source \\\n \"$ELSEWHERE/a.sh\"", []string{}, true},
		{"break inside the name", "source ./a\\\n.sh", []string{lib}, false},
		{"quoted name with a space", "source \"./lib dir/\\\nb.sh\"", []string{spaced}, false},
		{"other text after a dot", "jq 'else . end' \\\n x", []string{}, false},
		{"comment does not go on", "# source \\\n\"$ELSEWHERE/a.sh\"", []string{}, false},
		{"escaped backslash does not go on", "echo source \\\\\n\"$ELSEWHERE/a.sh\"", []string{}, false},
	}
	const script = `const r=require(process.argv[1]).sourcedClosure(process.argv[2],process.argv[3]);console.log(JSON.stringify(r))`
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			file := write("case.sh", c.body+"\n")
			got, err := SourcedClosure(file, root)
			if err != nil {
				t.Fatal(err)
			}
			raw, err := exec.Command("node", "-e", script, module, file, root).Output()
			if err != nil {
				t.Fatal(err)
			}
			var node struct{ Libs, Unresolved []string }
			if err := json.Unmarshal(raw, &node); err != nil {
				t.Fatal(err)
			}
			for reader, r := range map[string]Closure{"program": got, "script runner": {Libs: node.Libs, Unresolved: node.Unresolved}} {
				if !slices.Equal(r.Libs, c.libs) || (len(r.Unresolved) > 0) != c.unresolved {
					t.Errorf("%s: libs %v unresolved %v", reader, r.Libs, r.Unresolved)
				}
			}
		})
	}
}

func TestFirstShellWord(t *testing.T) {
	cases := map[string]string{
		`"a b" c`:              `"a b"`,
		`$(dirname "$0")/x; y`: `$(dirname "$0")/x`,
		`'a;b'|c`:              `'a;b'`,
		`a\ b c`:               `a\ b`,
		`x) y`:                 `x`,
		`(a b)c d`:             `(a b)c`,
	}
	for in, want := range cases {
		if got := firstShellWord(in); got != want {
			t.Errorf("%q: got %q, want %q", in, got, want)
		}
	}
}

func TestCountUps(t *testing.T) {
	if n := countUps(`$(cd "$(dirname "$0")/../.." && pwd)`); n != 2 {
		t.Errorf("got %d", n)
	}
	if n := countUps(`/..x`); n != 0 {
		t.Errorf("got %d", n)
	}
}
