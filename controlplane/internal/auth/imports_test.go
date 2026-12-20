package auth

import (
	"go/ast"
	"go/parser"
	"go/token"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// forbidden reports an import or string literal that breaks T11. Imports must
// be standard library, which also rules out any transitive telemetry reader.
// inventory.go alone may also import the control store, for its write rows.
func forbidden(name string, f *ast.File) []string {
	var bad []string
	for _, i := range f.Imports {
		p, _ := strconv.Unquote(i.Path.Value)
		if name == "inventory.go" && p == "himmel/controlplane/internal/store/control" {
			continue
		}
		first, _, _ := strings.Cut(p, "/")
		if strings.Contains(p, "telemetryread") || strings.Contains(first, ".") || first == "himmel" {
			bad = append(bad, p)
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		if l, ok := n.(*ast.BasicLit); ok && l.Kind == token.STRING && strings.Contains(l.Value, "himmel-state") {
			bad = append(bad, l.Value)
		}
		return true
	})
	return bad
}

func TestImportGraphT11(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	checked := 0
	for _, name := range files {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		f, err := parser.ParseFile(token.NewFileSet(), name, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		if bad := forbidden(name, f); len(bad) > 0 {
			t.Errorf("%s: %v", name, bad)
		}
		checked++
	}
	if checked == 0 {
		t.Fatal("no files checked")
	}
	f, err := parser.ParseFile(token.NewFileSet(), "x.go",
		`package x; import _ "himmel/controlplane/internal/telemetryread"; var p = "himmel-state.db"`, 0)
	if err != nil || len(forbidden("x.go", f)) != 2 {
		t.Fatal("the check does not catch a violation", err)
	}
}
