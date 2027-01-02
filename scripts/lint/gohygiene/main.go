package main

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

func collect(root string) ([]string, error) {
	info, err := os.Stat(root)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() {
		return []string{root}, nil
	}
	var files []string
	walkRoot := root + string(os.PathSeparator)
	err = filepath.WalkDir(walkRoot, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := d.Name()
		if d.IsDir() && p != walkRoot && (name == "vendor" || name == "testdata" || name == "node_modules" || strings.HasPrefix(name, ".")) {
			return filepath.SkipDir
		}
		if !d.IsDir() && strings.HasSuffix(name, ".go") {
			files = append(files, p)
		}
		return nil
	})
	if err == nil && len(files) == 0 {
		err = fmt.Errorf("%s holds no Go files", root)
	}
	return files, err
}

type change struct {
	label, tip string
	bases      []string
}

// readManifest reads NUL-terminated records: label, tip file, base files, then an empty field.
func readManifest(path string) ([]change, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var out []change
	var rec []string
	for _, f := range strings.Split(string(data), "\x00") {
		if f != "" {
			rec = append(rec, f)
			continue
		}
		if len(rec) >= 2 {
			out = append(out, change{rec[0], rec[1], rec[2:]})
		}
		rec = nil
	}
	return out, nil
}

func checkFile(label, path string) ([]Finding, error) {
	src, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return Check(label, src)
}

// added returns the findings of tip that no finding of base accounts for.
func added(tip, base []Finding) []Finding {
	seen := map[string]int{}
	for _, f := range base {
		seen[f.Reason+"\x00"+f.Text]++
	}
	var out []Finding
	for _, f := range tip {
		k := f.Reason + "\x00" + f.Text
		if seen[k] > 0 {
			seen[k]--
			continue
		}
		out = append(out, f)
	}
	return out
}

// runDiff refuses a file that holds more findings than every base version of it; a base that does not parse allows none.
func runDiff(manifest string) int {
	changes, err := readManifest(manifest)
	if err != nil {
		fmt.Fprintf(os.Stderr, "check-go-hygiene: %v\n", err)
		return 2
	}
	bad, over := 0, 0
	for _, c := range changes {
		tip, err := checkFile(c.label, c.tip)
		if err != nil {
			fmt.Fprintf(os.Stderr, "check-go-hygiene: cannot parse %v\n", err)
			return 2
		}
		grown, err := tooComplex(c)
		if err != nil {
			fmt.Fprintf(os.Stderr, "check-go-hygiene: cannot parse %v\n", err)
			return 2
		}
		for _, g := range grown {
			over++
			fmt.Println(g)
		}
		var base []Finding
		for _, b := range c.bases {
			if found, err := checkFile(c.label, b); err == nil && len(found) > len(base) {
				base = found
			}
		}
		if len(tip) <= len(base) {
			continue
		}
		bad++
		fmt.Printf("%s: %d finding(s), the base's version allows %d\n", c.label, len(tip), len(base))
		for _, f := range added(tip, base) {
			fmt.Printf("  %s\n", f)
		}
	}
	if bad > 0 {
		fmt.Fprintf(os.Stderr, "check-go-hygiene: %d changed file(s) add a stray comment; policy: docs/internals/code-comments.md\n", bad)
	}
	if bad+over > 0 {
		return 1
	}
	fmt.Printf("check-go-hygiene: %d changed file(s) add nothing\n", len(changes))
	return 0
}

func run(args []string) int {
	if len(args) == 2 && args[0] == "-diff" {
		return runDiff(args[1])
	}
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "usage: check-go-hygiene.sh <file.go|dir>...")
		return 2
	}
	var all []string
	for _, a := range args {
		found, err := collect(a)
		if err != nil {
			fmt.Fprintf(os.Stderr, "check-go-hygiene: %v\n", err)
			return 2
		}
		all = append(all, found...)
	}
	count := 0
	for _, f := range all {
		src, err := os.ReadFile(f)
		if err != nil {
			fmt.Fprintf(os.Stderr, "check-go-hygiene: %v\n", err)
			return 2
		}
		fnds, err := Check(f, src)
		if err != nil {
			fmt.Fprintf(os.Stderr, "check-go-hygiene: cannot parse %v\n", err)
			return 2
		}
		for _, fd := range fnds {
			fmt.Println(fd)
		}
		count += len(fnds)
	}
	if count > 0 {
		fmt.Fprintf(os.Stderr, "check-go-hygiene: %d stray comment(s) in %d file(s) scanned\n", count, len(all))
		return 1
	}
	fmt.Printf("check-go-hygiene: %d file(s) clean\n", len(all))
	return 0
}

func main() {
	os.Exit(run(os.Args[1:]))
}
