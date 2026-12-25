package parse

import (
	"bufio"
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

type corpusRow struct {
	ID  string `json:"id"`
	Src string `json:"src"`
}

type goldenRow struct {
	ID    string `json:"id"`
	OK    bool   `json:"ok"`
	Model *Model `json:"model"`
}

func readJSONL[T any](t *testing.T, path string) []T {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := f.Close(); err != nil {
			t.Error(err)
		}
	}()
	var rows []T
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<24)
	for sc.Scan() {
		var r T
		if err := json.Unmarshal(sc.Bytes(), &r); err != nil {
			t.Fatalf("%s: %v", path, err)
		}
		rows = append(rows, r)
	}
	if err := sc.Err(); err != nil {
		t.Fatal(err)
	}
	return rows
}

func TestCorpusParityWithShfmt(t *testing.T) {
	corpus := readJSONL[corpusRow](t, "testdata/corpus.jsonl")
	golden := readJSONL[goldenRow](t, "testdata/golden.jsonl")
	if len(corpus) != len(golden) || len(corpus) < 100 {
		t.Fatalf("corpus %d rows, golden %d rows", len(corpus), len(golden))
	}
	for i, c := range corpus {
		g := golden[i]
		if g.ID != c.ID {
			t.Fatalf("row %d: corpus %s, golden %s", i, c.ID, g.ID)
		}
		got, err := Extract(c.Src)
		if (err == nil) != g.OK {
			t.Errorf("%s: parse error %v, shfmt ok=%v", c.ID, err, g.OK)
			continue
		}
		if g.OK && !reflect.DeepEqual(got, *g.Model) {
			a, _ := json.Marshal(got)
			b, _ := json.Marshal(g.Model)
			t.Errorf("%s:\n core  %s\n shfmt %s", c.ID, a, b)
		}
	}
}

func lit(s string) *string { return &s }

func TestExtractShapes(t *testing.T) {
	m, err := Extract("FOO=1 cat 'a b' \"$x\" <<'EOF' 2>/dev/null\nbody $y\nEOF")
	if err != nil {
		t.Fatal(err)
	}
	if len(m.Commands) != 1 {
		t.Fatalf("commands %+v", m.Commands)
	}
	c := m.Commands[0]
	if !reflect.DeepEqual(c.Assigns, []string{"FOO"}) {
		t.Errorf("assigns %v", c.Assigns)
	}
	if *c.Args[0].Lit != "cat" || *c.Args[1].Lit != "a b" || c.Args[2].Lit != nil {
		t.Errorf("args %+v", c.Args)
	}
	if len(m.Redirects) != 2 {
		t.Fatalf("redirects %+v", m.Redirects)
	}
	h := m.Redirects[0]
	if h.Op != "<<" || h.Hdoc == nil || !reflect.DeepEqual(h.Hdoc.Lit, lit("body $y\n")) {
		t.Errorf("heredoc %+v", h)
	}
	r := m.Redirects[1]
	if r.Op != ">" || r.N == nil || *r.N != "2" || *r.Word.Lit != "/dev/null" {
		t.Errorf("redirect %+v", r)
	}
}

func TestDynamicWordsAreNotLiteral(t *testing.T) {
	for _, src := range []string{"echo $x", "echo $(id)", "echo `id`", "echo $'a'", "echo $\"a\"", "echo ${x}y", "echo \"a$x\""} {
		m, err := Extract(src)
		if err != nil {
			t.Fatal(err)
		}
		if m.Commands[0].Args[1].Lit != nil {
			t.Errorf("%q: arg is literal %q", src, *m.Commands[0].Args[1].Lit)
		}
	}
}

func TestUnescape(t *testing.T) {
	cases := map[string]string{
		`\a\ b`:      "a b",
		"a\\\nb":     "ab",
		`"\a\$"`:     `\a$`,
		`"\\\""`:     `\"`,
		`'\n'`:       `\n`,
		"\"a\\\nb\"": "ab",
	}
	for src, want := range cases {
		m, err := Extract("echo " + src)
		if err != nil {
			t.Fatalf("%q: %v", src, err)
		}
		if got := m.Commands[0].Args[1].Lit; got == nil || *got != want {
			t.Errorf("%q: got %v, want %q", src, got, want)
		}
	}
}

func TestSubstitutionCommandsAreExtracted(t *testing.T) {
	m, err := Extract("echo $(cat a; rm b) <(ls)")
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, c := range m.Commands {
		names = append(names, *c.Args[0].Lit)
	}
	if !reflect.DeepEqual(names, []string{"echo", "cat", "rm", "ls"}) {
		t.Errorf("commands %v", names)
	}
}

func TestParseError(t *testing.T) {
	if _, err := Extract("echo \"open"); err == nil {
		t.Error("an unterminated quote must not parse")
	}
}
