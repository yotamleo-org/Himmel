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
	"unicode"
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
	declHintRe  = regexp.MustCompile(`^(func|var|const|type|import)\b`)
	outputRe    = regexp.MustCompile(`(?i)^(unordered )?output:`)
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

func addGenDocs(set map[*ast.CommentGroup]bool, d *ast.GenDecl) {
	addDoc(set, d.Doc)
	for _, s := range d.Specs {
		switch s := s.(type) {
		case *ast.TypeSpec:
			addDoc(set, s.Doc)
			addDoc(set, s.Comment)
		case *ast.ValueSpec:
			addDoc(set, s.Doc)
			addDoc(set, s.Comment)
		}
	}
	ast.Inspect(d, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.BlockStmt:
			return false
		case *ast.Field:
			addDoc(set, n.Doc)
			addDoc(set, n.Comment)
		}
		return true
	})
}

func collectDocs(file *ast.File) map[*ast.CommentGroup]bool {
	docs := map[*ast.CommentGroup]bool{}
	addDoc(docs, file.Doc)
	for _, d := range file.Decls {
		switch d := d.(type) {
		case *ast.FuncDecl:
			addDoc(docs, d.Doc)
			if d.Body != nil {
				ast.Inspect(d.Body, func(n ast.Node) bool {
					if g, ok := n.(*ast.GenDecl); ok && g.Tok == token.TYPE {
						addGenDocs(docs, g)
						return false
					}
					return true
				})
			}
		case *ast.GenDecl:
			addGenDocs(docs, d)
		}
	}
	return docs
}

func isExample(fn *ast.FuncDecl) bool {
	rest, ok := strings.CutPrefix(fn.Name.Name, "Example")
	if !ok || fn.Body == nil || fn.Recv != nil || fn.Type.Params.NumFields() > 0 || fn.Type.Results.NumFields() > 0 {
		return false
	}
	return rest == "" || !unicode.IsLower(rune(rest[0]))
}

// exampleOutputs returns the output comment of each Example function: the last comment group in its body when it opens with an Output marker.
func exampleOutputs(file *ast.File) map[*ast.CommentGroup]bool {
	set := map[*ast.CommentGroup]bool{}
	for _, d := range file.Decls {
		fn, ok := d.(*ast.FuncDecl)
		if !ok || !isExample(fn) {
			continue
		}
		var last *ast.CommentGroup
		for _, g := range file.Comments {
			if g.Pos() > fn.Body.Lbrace && g.End() <= fn.Body.Rbrace {
				last = g
			}
		}
		if last != nil && outputRe.MatchString(strings.TrimSpace(last.Text())) {
			set[last] = true
		}
	}
	return set
}

// commentedDecl reports whether a whole comment group is a commented-out top-level declaration.
func commentedDecl(g *ast.CommentGroup) bool {
	t := strings.TrimSpace(g.Text())
	if !declHintRe.MatchString(t) {
		return false
	}
	_, err := parser.ParseFile(token.NewFileSet(), "", "package p\n"+t+"\n", 0)
	return err == nil
}

// Check parses src as Go and returns the refused comments, or an error when src is not valid Go.
func Check(filename string, src []byte) ([]Finding, error) {
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, filename, src, parser.ParseComments)
	if err != nil {
		return nil, err
	}
	docs := collectDocs(file)
	outputs := exampleOutputs(file)
	var out []Finding
	for _, g := range file.Comments {
		beforePackage := g.End() < file.Package
		if beforePackage && !docs[g] && commentedDecl(g) {
			out = append(out, Finding{filename, fset.PositionFor(g.Pos(), false).Line, "commented-out code"})
			continue
		}
		for _, c := range g.List {
			line := fset.PositionFor(c.Slash, false).Line
			text := commentText(c)
			if m := nolintRe.FindStringSubmatch(text); m != nil {
				if !nolintOKRe.MatchString(m[1] + m[2]) {
					out = append(out, Finding{filename, line, "nolint without a linter and a '// reason'"})
				}
				continue
			}
			if isDirective(c) || docs[g] || outputs[g] || (beforePackage && !looksLikeCode(text)) {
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
