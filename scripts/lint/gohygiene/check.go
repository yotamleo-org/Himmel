// Package main is the Go comment hygiene checker: it parses Go source with go/parser and
// reports every comment that is not a doc comment, a directive, a lint reason or a rationale header.
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"regexp"
	"sort"
	"strings"
)

// Finding is one refused comment.
type Finding struct {
	File   string
	Line   int
	Reason string
}

func (f Finding) String() string {
	return fmt.Sprintf("%s:%d: %s", f.File, f.Line, f.Reason)
}

var (
	nolintRe    = regexp.MustCompile(`^nolint(:\S*)?(\s.*)?$`)
	nolintOKRe  = regexp.MustCompile(`^:[A-Za-z0-9_,-]+\s+//\s*\S`)
	rationaleRe = regexp.MustCompile(`^(Why|Rationale|Evidence|Reason|Invariant):`)
	codeHintRe  = regexp.MustCompile(`[(){};=]|^(return|break|continue|defer|go)\b`)
)

func commentText(c *ast.Comment) string {
	t := c.Text
	if strings.HasPrefix(t, "//") {
		return strings.TrimSpace(t[2:])
	}
	t = strings.TrimSuffix(strings.TrimPrefix(t, "/*"), "*/")
	return strings.TrimSpace(t)
}

func isDirective(c *ast.Comment) bool {
	for _, p := range []string{"//go:", "//line ", "//export ", "//extern ", "// +build ", "//+build "} {
		if strings.HasPrefix(c.Text, p) {
			return true
		}
	}
	return false
}

func looksLikeCode(text string) bool {
	if text == "" || !codeHintRe.MatchString(text) {
		return false
	}
	src := "package p\nfunc _() {\n" + text + "\n}\n"
	_, err := parser.ParseFile(token.NewFileSet(), "", src, 0)
	return err == nil
}

func addDoc(set map[*ast.CommentGroup]bool, g *ast.CommentGroup) {
	if g != nil {
		set[g] = true
	}
}

func collectDocs(file *ast.File) map[*ast.CommentGroup]bool {
	docs := map[*ast.CommentGroup]bool{}
	addDoc(docs, file.Doc)
	for _, d := range file.Decls {
		switch d := d.(type) {
		case *ast.FuncDecl:
			addDoc(docs, d.Doc)
		case *ast.GenDecl:
			addDoc(docs, d.Doc)
			for _, s := range d.Specs {
				switch s := s.(type) {
				case *ast.TypeSpec:
					addDoc(docs, s.Doc)
					addDoc(docs, s.Comment)
				case *ast.ValueSpec:
					addDoc(docs, s.Doc)
					addDoc(docs, s.Comment)
				}
			}
			ast.Inspect(d, func(n ast.Node) bool {
				switch n := n.(type) {
				case *ast.BlockStmt:
					return false
				case *ast.Field:
					addDoc(docs, n.Doc)
					addDoc(docs, n.Comment)
				}
				return true
			})
		}
	}
	return docs
}

// Check parses src as Go and returns the refused comments, or an error when src is not valid Go.
func Check(filename string, src []byte) ([]Finding, error) {
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, filename, src, parser.ParseComments)
	if err != nil {
		return nil, err
	}
	docs := collectDocs(file)
	var out []Finding
	for _, g := range file.Comments {
		beforePackage := g.End() < file.Package
		for _, c := range g.List {
			line := fset.Position(c.Slash).Line
			text := commentText(c)
			if m := nolintRe.FindStringSubmatch(text); m != nil {
				if !nolintOKRe.MatchString(m[1] + m[2]) {
					out = append(out, Finding{filename, line, "nolint without a linter and a '// reason'"})
				}
				continue
			}
			if isDirective(c) || beforePackage || docs[g] {
				continue
			}
			if rationaleRe.MatchString(commentText(g.List[0])) {
				continue
			}
			if looksLikeCode(text) {
				out = append(out, Finding{filename, line, "commented-out code"})
				continue
			}
			out = append(out, Finding{filename, line, "stray comment outside a doc comment, directive, nolint reason or rationale header"})
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Line < out[j].Line })
	return out, nil
}
