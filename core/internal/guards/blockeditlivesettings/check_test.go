package blockeditlivesettings

import (
	"flag"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/scripttest"
	"himmel/core/internal/shell"
)

var record = flag.Bool("record", false, "write the script's answers into testdata")

func suite(tb testing.TB) scripttest.Suite {
	tb.Helper()
	script, err := filepath.Abs("../../../../scripts/hooks/block-edit-live-settings.sh")
	if err != nil {
		tb.Fatal(err)
	}
	check := func(in guards.Input) (guards.Decision, error) { return Check(in, filepath.Dir(script)) }
	return scripttest.Suite{Script: script, Data: "../blockeditlivesettings-fixtures/testdata", Check: check, Home: "home", Exact: true, Runner: true, Audited: true}
}

func recorded(cases []scripttest.Case) bool {
	return !slices.ContainsFunc(cases, func(c scripttest.Case) bool { return c.Refuse && c.Message == "" })
}

func TestSameAnswerAsScript(t *testing.T) {
	s := suite(t)
	if !*record && !recorded(scripttest.Load(t, filepath.Join(s.Data, "cases.jsonl"))) {
		t.Skip("the script's answers are not recorded yet: run with -record")
	}
	scripttest.Compare(t, s, *record)
}

func TestAnswers(t *testing.T) {
	tools := t.TempDir()
	if err := os.WriteFile(filepath.Join(tools, "shfmt"), []byte("#!/bin/sh\nexit 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", tools+string(os.PathListSeparator)+os.Getenv("PATH"))
	s := suite(t)
	w := scripttest.NewWorld(t, s)
	for _, c := range scripttest.Load(t, filepath.Join(s.Data, "cases.jsonl")) {
		got := w.Go(c)
		if got.Refuse != c.Refuse {
			t.Errorf("%s: refuse %v, want %v\n input %.300s\n message %.200q", c.Name, got.Refuse, c.Refuse, c.Payload(), got.Message)
		}
		if got.Refuse != strings.HasPrefix(got.Message, "⛔ "+name) {
			t.Errorf("%s: refuse %v with message %.200q", c.Name, got.Refuse, got.Message)
		}
	}
}

func TestFaultsAreNoticed(t *testing.T) {
	s := suite(t)
	w := scripttest.NewWorld(t, s)
	cases := scripttest.Load(t, filepath.Join(s.Data, "cases.jsonl"))
	never := shell.NewERE(`^never$a`)
	for name, fault := range map[string]func() func(){
		"a write verb is not known": func() func() {
			old := writeVerbRE
			writeVerbRE = never
			return func() { writeVerbRE = old }
		},
		"a wrapper is not looked through": func() func() {
			old := wrappers
			wrappers = nil
			return func() { wrappers = old }
		},
		"the folder of the session registry is not known": func() func() {
			old := registryHomeRE
			registryHomeRE = never
			return func() { registryHomeRE = old }
		},
	} {
		undo := fault()
		noticed := slices.ContainsFunc(cases, func(c scripttest.Case) bool {
			return w.Go(c) != scripttest.Answer{Refuse: c.Refuse, Message: c.Message}
		})
		undo()
		if !noticed {
			t.Errorf("%s: no case notices it", name)
		}
	}
}

func TestPatternsStandInScript(t *testing.T) {
	bare := strings.NewReplacer(`\`, "", `'`, "", `"`, "", "`", "", " ", "", "\n", "", "\t", "")
	text, err := os.ReadFile(suite(t).Script)
	if err != nil {
		t.Fatal(err)
	}
	script := bare.Replace(string(text))
	source, err := os.ReadFile("patterns.go")
	if err != nil {
		t.Fatal(err)
	}
	built := map[string]bool{
		"pyFirstLineRE": true, "pyOpenRE": true, "pyWriteOpenRE": true, "pyVarOpenRE": true,
		"pyAliasRE": true, "pyImportLineRE": true, "pyImportRE": true,
	}
	patterns, lists, _ := strings.Cut(string(source), "// The word lists")
	found := regexp.MustCompile(`(?m)^\t(\w+)\s+= shell\.NewERE\((.*)\)$`).FindAllStringSubmatch(patterns, -1)
	if len(found) != strings.Count(patterns, "NewERE(") {
		t.Fatalf("read %d of %d patterns", len(found), strings.Count(patterns, "NewERE("))
	}
	for _, m := range found {
		pattern := bare.Replace(strings.ReplaceAll(m[2], "` + \"`\" + `", ""))
		if strings.Contains(script, pattern) == built[m[1]] {
			t.Errorf("%s: stands in the script: %v", m[1], built[m[1]])
		}
	}
	prompts := regexp.MustCompile(`^PS[0-9]$`)
	for _, m := range regexp.MustCompile(`"([^"]+)"`).FindAllStringSubmatch(lists, -1) {
		if !strings.Contains(script, prompts.ReplaceAllString(m[1], "PS[0-9]")) {
			t.Errorf("the script does not name %q", m[1])
		}
	}
}
