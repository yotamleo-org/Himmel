package memory

import (
	"go/ast"
	"go/parser"
	"go/token"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
)

var writers = []string{
	"Create", "CreateTemp", "WriteFile", "Mkdir", "MkdirAll", "MkdirTemp", "Remove", "RemoveAll", "Rename",
	"Truncate", "Chmod", "Chown", "Chtimes", "Link", "Symlink", "O_WRONLY", "O_RDWR", "O_CREATE", "O_APPEND", "O_TRUNC",
}

// breaches reports an import or identifier that would let the memory core
// write, run a process, reach the network or reach signing and control state.
func breaches(f *ast.File) []string {
	var bad []string
	for _, i := range f.Imports {
		p, _ := strconv.Unquote(i.Path.Value)
		first, _, _ := strings.Cut(p, "/")
		ours := p == "himmel/controlplane/internal/memory" || strings.HasPrefix(p, "himmel/controlplane/internal/memory/")
		if (!ours && (first == "himmel" || strings.Contains(first, "."))) || first == "net" || p == "os/exec" || p == "unsafe" {
			bad = append(bad, p)
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		switch v := n.(type) {
		case *ast.SelectorExpr:
			x, _ := v.X.(*ast.Ident)
			raw := x != nil && x.Name == "syscall" && v.Sel.Name != "O_NONBLOCK"
			if raw || slices.Contains(writers, v.Sel.Name) {
				bad = append(bad, v.Sel.Name)
			}
		case *ast.BasicLit:
			if v.Kind == token.STRING && strings.Contains(v.Value, "himmel-state") {
				bad = append(bad, v.Value)
			}
		}
		return true
	})
	return bad
}

func TestImportsAndNoWrites(t *testing.T) {
	checked := 0
	for _, pattern := range []string{"*.go", "*/*.go", "*/*/*.go"} {
		files, err := filepath.Glob(pattern)
		if err != nil {
			t.Fatal(err)
		}
		for _, name := range files {
			if strings.HasSuffix(name, "_test.go") {
				continue
			}
			f, err := parser.ParseFile(token.NewFileSet(), name, nil, 0)
			if err != nil {
				t.Fatal(err)
			}
			if bad := breaches(f); len(bad) > 0 {
				t.Errorf("%s: %v", name, bad)
			}
			checked++
		}
	}
	if checked < 10 {
		t.Fatal("too few files checked", checked)
	}
	f, err := parser.ParseFile(token.NewFileSet(), "x.go",
		`package x; import (_ "os/exec"; _ "himmel/controlplane/internal/sign"); func f() { os.WriteFile("himmel-state.db", nil, 0); syscall.Sync() }`, 0)
	if err != nil || len(breaches(f)) != 5 {
		t.Fatal("the check does not catch a violation", err)
	}
}
