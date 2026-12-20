package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRun(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "profile", "builtin", "design")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	rules := filepath.Join(root, "rules.md")
	for name, body := range map[string]string{
		rules:                      "- a rule [enforced: no-push]\n",
		filepath.Join(dir, "a.md"): "---\nkind: fact\n---\nEnforced by no-push: covered\n",
	} {
		if err := os.WriteFile(name, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	profile := []string{"--memory-root", root, "--profile", "builtin:design"}
	for _, c := range []struct {
		args []string
		code int
		out  string
	}{
		{append([]string{"lint", "--rule-file", rules}, profile...), 0, ""},
		{append([]string{"lint"}, profile...), 1, `"code":"forbidden_matcher"`},
		{append([]string{"scan"}, profile...), 0, `design#a","scope":"profile","kind":"fact"`},
		{append([]string{"render"}, profile...), 0, "- a (fact): Enforced by"},
		{[]string{"render", "--memory-root", root, "--estimate", "builtin:design"}, 0, `{"scope":"builtin:design","bytes":41,"tokens":11,"basis":"estimate"}`},
		{[]string{"render", "--estimate", "builtin:design"}, 2, ""},
		{[]string{"lint"}, 2, ""},
		{[]string{"delete"}, 2, ""},
		{nil, 2, ""},
	} {
		var out, errs strings.Builder
		if code := run(c.args, &out, &errs); code != c.code || !strings.Contains(out.String(), c.out) {
			t.Errorf("%v: %d %q %q", c.args, code, out.String(), errs.String())
		}
	}
}
