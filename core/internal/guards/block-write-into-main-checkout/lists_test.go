package maincheckout

import (
	"go/ast"
	"go/constant"
	"go/importer"
	"go/parser"
	"go/token"
	"go/types"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

var scriptSpaces = regexp.MustCompile(`\\?\s+`)

func TestListsStandInScript(t *testing.T) {
	data, err := os.ReadFile(filepath.Join(hooksDir(t), "block-write-into-main-checkout.sh"))
	if err != nil {
		t.Fatal(err)
	}
	lib, err := os.ReadFile(filepath.Join(hooksDir(t), "../guardrails/lib.sh"))
	if err != nil {
		t.Fatal(err)
	}
	plain := func(s string) string { return scriptSpaces.ReplaceAllString(s, "") }
	text := string(data) + string(lib)
	texts := []string{plain(text), plain(strings.ReplaceAll(text, `\\`, `\`)), plain(strings.NewReplacer(`\$`, `$`, `\"`, `"`).Replace(text))}
	look := func(name, value string) {
		parts := []string{value}
		if strings.HasSuffix(name, "Text") {
			parts = strings.Split(value, "\n")
		}
		for _, p := range parts {
			if !slices.ContainsFunc(texts, func(s string) bool { return strings.Contains(s, plain(p)) }) {
				t.Errorf("%s is not in the script: %s", name, p)
			}
		}
	}
	files := token.NewFileSet()
	var parsed []*ast.File
	for _, name := range []string{"lists.go", "astlists.go"} {
		f, err := parser.ParseFile(files, name, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		f.Decls = slices.DeleteFunc(f.Decls, func(d ast.Decl) bool {
			g, ok := d.(*ast.GenDecl)
			return !ok || g.Tok != token.CONST
		})
		f.Imports = nil
		parsed = append(parsed, f)
	}
	conf := types.Config{Importer: importer.Default()}
	pkg, err := conf.Check("lists", files, parsed, nil)
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, name := range pkg.Scope().Names() {
		c, ok := pkg.Scope().Lookup(name).(*types.Const)
		if !ok {
			continue
		}
		n++
		look(name, constant.StringVal(c.Val()))
	}
	if n < 80 {
		t.Errorf("only %d lists were looked up", n)
	}
	for kind, reason := range denyReasons {
		look("denyReasons "+kind, reason)
	}
}
