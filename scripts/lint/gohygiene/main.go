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

func run(args []string) int {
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
