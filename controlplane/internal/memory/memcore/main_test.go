package main

import (
	"io"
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

type errWriter struct{}

func (errWriter) Write([]byte) (int, error) { return 0, io.ErrClosedPipe }

func TestSourcesAndRefusals(t *testing.T) {
	root := t.TempDir()
	profileDir := filepath.Join(root, "profile", "builtin", "design")
	globalDir := filepath.Join(root, "global")
	repoDir := filepath.Join(root, "repo")
	badDir := filepath.Join(root, "bad")
	for _, d := range []string{profileDir, globalDir, repoDir, badDir} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for name, body := range map[string]string{
		filepath.Join(profileDir, "a.md"): "---\nkind: fact\n---\nEnforced by no-push: covered\n",
		filepath.Join(globalDir, "g.md"):  "---\nkind: fact\n---\nglobal fact\n",
		filepath.Join(repoDir, "r.md"):    "---\nkind: fact\n---\nrepo fact\n",
	} {
		if err := os.WriteFile(name, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(filepath.Join(root, "missing.md"), filepath.Join(badDir, "bad.md")); err != nil {
		t.Fatal(err)
	}
	profile := []string{"--memory-root", root, "--profile", "builtin:design"}
	for _, c := range []struct {
		args []string
		code int
		out  string
		err  string
	}{
		{[]string{"scan", "--global", globalDir, "--repo", repoDir, "--repo-key", "himmel"}, 0, `"scope":"repo","kind":"fact"`, ""},
		{[]string{"scan", "--global", globalDir}, 0, `"scope":"global","kind":"fact"`, ""},
		{[]string{"scan", "--global", badDir}, 1, "[]\n", "symlink leaves the store or does not resolve"},
		{[]string{"lint", "--global", badDir}, 1, "", "refused "},
		{append([]string{"render", "--global", badDir}, profile...), 0, "- a (fact): Enforced by", "refused "},
		{[]string{"scan", "--global", globalDir, "--repo", globalDir}, 2, "", "duplicate memory"},
		{append([]string{"render", "--global", globalDir, "--repo", globalDir}, profile...), 2, "", "duplicate memory"},
		{[]string{"lint"}, 2, "", "no memory folder given"},
	} {
		var out, errs strings.Builder
		if code := run(c.args, &out, &errs); code != c.code || !strings.Contains(out.String(), c.out) || !strings.Contains(errs.String(), c.err) {
			t.Errorf("%v: %d %q %q", c.args, code, out.String(), errs.String())
		}
	}
	var errs strings.Builder
	if code := run(append([]string{"lint"}, profile...), errWriter{}, &errs); code != 2 || !strings.Contains(errs.String(), "closed pipe") {
		t.Errorf("lint write failure: %d %q", code, errs.String())
	}
}
