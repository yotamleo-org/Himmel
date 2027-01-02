// Command memcore drives the memory core. It only reads.
//
//	memcore scan|lint|render [--global DIR] [--repo DIR --repo-key KEY]
//	    [--memory-root DIR --profile ID] [--rule-file FILE]...
//	memcore render --memory-root DIR --estimate ID
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"regexp"

	"himmel/controlplane/internal/memory"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

var tag = regexp.MustCompile(`\[enforced: ([^\]]+)\]`)

// run exits 2 on an error and 1 on a lint finding, or on a refused path under
// scan and lint; render only warns about a refused path.
func run(args []string, stdout, stderr io.Writer) int {
	code, err := command(args, stdout, stderr)
	if err != nil {
		_, _ = fmt.Fprintln(stderr, "memcore:", err)
		return 2
	}
	return code
}

func command(args []string, stdout, stderr io.Writer) (int, error) {
	if len(args) == 0 {
		return 0, errors.New("want scan, lint or render")
	}
	verb := args[0]
	if verb != "scan" && verb != "lint" && verb != "render" {
		return 0, fmt.Errorf("unknown command %q", verb)
	}
	flags := flag.NewFlagSet(verb, flag.ContinueOnError)
	flags.SetOutput(stderr)
	global := flags.String("global", "", "global memory folder")
	repo := flags.String("repo", "", "repo memory folder")
	repoKey := flags.String("repo-key", "", "repository identity")
	root := flags.String("memory-root", "", "Himmel memory root")
	profile := flags.String("profile", "", "builtin:<name> or custom:<name>")
	estimate := flags.String("estimate", "", "render: print the size estimate of this profile")
	var enforced []string
	flags.Func("rule-file", "rule file whose [enforced: name] tags a note may point to", func(name string) error {
		data, err := os.ReadFile(name)
		for _, m := range tag.FindAllSubmatch(data, -1) {
			enforced = append(enforced, string(m[1]))
		}
		return err
	})
	if err := flags.Parse(args[1:]); err != nil {
		return 0, err
	}
	if flags.NArg() > 0 {
		return 0, fmt.Errorf("unexpected argument %q", flags.Arg(0))
	}
	if *estimate != "" {
		if verb != "render" || (*profile != "" && *profile != *estimate) {
			return 0, errors.New("--estimate belongs to render and names the profile")
		}
		*profile = *estimate
	}
	if verb == "render" && (*profile == "" || *root == "") {
		return 0, errors.New("render needs --memory-root and a profile")
	}
	if (*root == "") != (*profile == "") {
		return 0, errors.New("--memory-root and --profile go together")
	}

	sources, err := collectSources(*global, *repo, *repoKey, *root, *profile)
	if err != nil {
		return 0, err
	}
	stores, rejected, err := memory.Scan(sources...)
	if err != nil {
		return 0, err
	}
	code := 0
	if len(rejected) > 0 && verb != "render" {
		code = 1
	}
	for _, r := range rejected {
		_, _ = fmt.Fprintf(stderr, "refused %q: %s\n", r.Path, r.Reason)
	}
	switch verb {
	case "scan":
		return scanNotes(code, stdout, stores, *repoKey, *profile)
	case "lint":
		return lintNotes(code, stdout, enforced, stores)
	default:
		return renderNotes(code, stdout, *profile, *estimate, stores)
	}
}

func collectSources(global, repo, repoKey, root, profile string) ([]memory.Source, error) {
	var sources []memory.Source
	if global != "" {
		sources = append(sources, memory.Source{Scope: memory.Global, Path: global})
	}
	if repo != "" {
		sources = append(sources, memory.Source{Scope: memory.Repo, Path: repo, Key: repoKey})
	}
	if root != "" {
		sources = append(sources, memory.Source{Scope: memory.Profile, Path: root, Key: profile})
	}
	if len(sources) == 0 {
		return nil, errors.New("no memory folder given")
	}
	return sources, nil
}

func scanNotes(code int, stdout io.Writer, stores []memory.Store, repoKey, profile string) (int, error) {
	idx, err := memory.BuildIndex(stores...)
	if err != nil {
		return 0, err
	}
	type note struct {
		ID    string       `json:"id"`
		Scope memory.Scope `json:"scope"`
		Kind  string       `json:"kind"`
		Class string       `json:"class"`
	}
	notes := []note{}
	for _, e := range idx.Resolve(repoKey, profile) {
		notes = append(notes, note{e.ID, e.Scope, e.Kind, e.Classification.Class})
	}
	return code, json.NewEncoder(stdout).Encode(notes)
}

func lintNotes(code int, stdout io.Writer, enforced []string, stores []memory.Store) (int, error) {
	found, err := memory.Lint(enforced, stores...)
	if err != nil {
		return 0, err
	}
	out := json.NewEncoder(stdout)
	for _, f := range found {
		if err := out.Encode(f); err != nil {
			return 0, err
		}
		code = 1
	}
	return code, nil
}

func renderNotes(code int, stdout io.Writer, profile, estimate string, stores []memory.Store) (int, error) {
	text, size, err := memory.Render(profile, stores...)
	if err != nil {
		return 0, err
	}
	if estimate != "" {
		return code, json.NewEncoder(stdout).Encode(size)
	}
	_, err = io.WriteString(stdout, text)
	return code, err
}
