// Package main is the Go comment hygiene checker: it parses Go source with go/parser and
// reports every comment that is not a doc comment, a directive, a lint reason or a rationale header.
package main

import (
	"bytes"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"regexp"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Finding is one refused comment.
type Finding struct {
	File   string
	Line   int
	Reason string
	Text   string
}

func (f Finding) String() string {
	return fmt.Sprintf("%s:%d: %s", f.File, f.Line, f.Reason)
}

var (
	nolintRe    = regexp.MustCompile(`^nolint(:\S*)?(\s.*)?$`)
	nolintOKRe  = regexp.MustCompile(`^:[A-Za-z0-9_,-]+\s+//\s*\S`)
	ignoreRe    = regexp.MustCompile(`^//lint:(file-)?ignore(\s|$)`)
	ignoreOKRe  = regexp.MustCompile(`^//lint:(file-)?ignore\s+\S+\s+\S`)
	importRe    = regexp.MustCompile(`^import\s+"[^"]+"$`)
	rationaleRe = regexp.MustCompile(`^(Why|Rationale|Evidence|Reason|Invariant):`)
	declHintRe  = regexp.MustCompile(`^(func|var|const|type|import)\b`)
	outputRe    = regexp.MustCompile(`(?i)^(unordered )?output:`)
	headerRe    = regexp.MustCompile(`(?i)^(copyright|spdx-license-identifier|licensed under|license:)`)
	generatedRe = regexp.MustCompile(`^// Code generated .* DO NOT EDIT\.$`)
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

// collectDocs returns the groups go/doc reads. The comment above an import is not one of them.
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
			if d.Tok != token.IMPORT {
				addGenDocs(docs, d)
			}
		}
	}
	return docs
}

func isExample(fn *ast.FuncDecl) bool {
	rest, ok := strings.CutPrefix(fn.Name.Name, "Example")
	if !ok || fn.Body == nil || fn.Recv != nil || fn.Type.Params.NumFields() > 0 || fn.Type.Results.NumFields() > 0 {
		return false
	}
	first, _ := utf8.DecodeRuneInString(rest)
	return rest == "" || !unicode.IsLower(first)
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

// parsesAsDecls reports whether text is one or more top-level Go declarations.
func parsesAsDecls(text string) bool {
	t := strings.TrimSpace(text)
	if !declHintRe.MatchString(t) {
		return false
	}
	_, err := parser.ParseFile(token.NewFileSet(), "", "package p\n"+t+"\n", 0)
	return err == nil
}

// statements returns the Go statements a whole text consists of, or nil when it is not code or does nothing.
func statements(text string) []ast.Stmt {
	if !codeHintRe.MatchString(strings.TrimSpace(text)) {
		return nil
	}
	file, err := parser.ParseFile(token.NewFileSet(), "", "package p\nfunc _() {\n"+text+"\n}\n", 0)
	if err != nil {
		return nil
	}
	body := file.Decls[0].(*ast.FuncDecl).Body.List
	for _, s := range body {
		switch s := s.(type) {
		case *ast.LabeledStmt:
			return nil
		case *ast.ExprStmt:
			if _, ok := s.X.(*ast.CallExpr); !ok {
				return nil
			}
		}
	}
	return body
}

// endsInStatements reports whether text is statements that open with more than a call, which prose may end with.
func endsInStatements(text string) bool {
	body := statements(text)
	if len(body) == 0 {
		return false
	}
	_, call := body[0].(*ast.ExprStmt)
	return !call
}

type codeRun struct {
	first, last int
	text        string
}

// commentedCode finds the unindented lines of a group that parse as top-level declarations, or else the statements it ends in; gofmt indents the code a doc shows.
func commentedCode(fset *token.FileSet, g *ast.CommentGroup) []codeRun {
	var texts []string
	var lines []int
	for _, c := range g.List {
		if isDirective(c) {
			continue
		}
		body := strings.TrimPrefix(c.Text, "//")
		if body == c.Text {
			body = strings.TrimSuffix(strings.TrimPrefix(c.Text, "/*"), "*/")
		}
		line := fset.PositionFor(c.Slash, false).Line
		for i, t := range strings.Split(body, "\n") {
			texts = append(texts, strings.TrimPrefix(t, " "))
			lines = append(lines, line+i)
		}
	}
	var runs []codeRun
	for i := 0; i < len(texts); i++ {
		if !declHintRe.MatchString(texts[i]) {
			continue
		}
		for end := len(texts); end > i; end-- {
			if parsesAsDecls(strings.Join(texts[i:end], "\n")) {
				runs = append(runs, codeRun{lines[i], lines[end-1], strings.TrimSpace(texts[i])})
				i = end - 1
				break
			}
		}
	}
	for i := 1; i < len(texts) && len(runs) == 0; i++ {
		if t := texts[i]; t != "" && t[0] != ' ' && t[0] != '\t' && endsInStatements(strings.Join(texts[i:], "\n")) {
			runs = append(runs, codeRun{lines[i], lines[len(lines)-1], strings.TrimSpace(t)})
		}
	}
	return runs
}

func inRun(runs []codeRun, line int) bool {
	for _, r := range runs {
		if line >= r.first && line <= r.last {
			return true
		}
	}
	return false
}

func startsLine(fset *token.FileSet, src []byte, pos token.Pos) bool {
	off := fset.PositionFor(pos, false).Offset
	return len(bytes.TrimSpace(src[bytes.LastIndexByte(src[:off], '\n')+1:off])) == 0
}

// cgoPreambles returns the comment groups cgo compiles as C: the doc of an import "C", or the doc of its declaration when that is the only import in it.
func cgoPreambles(file *ast.File) map[*ast.CommentGroup]bool {
	set := map[*ast.CommentGroup]bool{}
	for _, d := range file.Decls {
		d, ok := d.(*ast.GenDecl)
		if !ok || d.Tok != token.IMPORT {
			continue
		}
		for _, s := range d.Specs {
			if s, ok := s.(*ast.ImportSpec); ok && s.Path.Value == `"C"` {
				if s.Doc == nil && len(d.Specs) == 1 {
					addDoc(set, d.Doc)
				}
				addDoc(set, s.Doc)
			}
		}
	}
	return set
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
	preambles := cgoPreambles(file)
	var out []Finding
	for _, g := range file.Comments {
		if preambles[g] {
			continue
		}
		beforePackage := g.End() < file.Package
		header := beforePackage && (headerRe.MatchString(commentText(g.List[0])) || generatedRe.MatchString(g.List[0].Text))
		rationale := rationaleRe.MatchString(commentText(g.List[0]))
		var runs []codeRun
		if (docs[g] || rationale || beforePackage) && startsLine(fset, src, g.Pos()) {
			runs = commentedCode(fset, g)
			if docs[g] && len(runs) == 0 && len(statements(g.Text())) > 0 {
				out = append(out, Finding{filename, fset.PositionFor(g.Pos(), false).Line, "commented-out code", commentText(g.List[0])})
				continue
			}
		}
		for _, r := range runs {
			out = append(out, Finding{filename, r.first, "commented-out code", r.text})
		}
		for _, c := range g.List {
			line := fset.PositionFor(c.Slash, false).Line
			text := commentText(c)
			if inRun(runs, line) {
				continue
			}
			if m := nolintRe.FindStringSubmatch(text); m != nil {
				if !nolintOKRe.MatchString(m[1] + m[2]) {
					out = append(out, Finding{filename, line, "nolint without a linter and a '// reason'", text})
				}
				continue
			}
			if ignoreRe.MatchString(c.Text) {
				if !ignoreOKRe.MatchString(c.Text) {
					out = append(out, Finding{filename, line, "lint:ignore without a check and a reason", text})
				}
				continue
			}
			if c.Slash > file.Name.End() && line == fset.PositionFor(file.Name.Pos(), false).Line && importRe.MatchString(text) {
				continue
			}
			if isDirective(c) || docs[g] || outputs[g] || header || rationale {
				continue
			}
			if looksLikeCode(text) {
				out = append(out, Finding{filename, line, "commented-out code", text})
				continue
			}
			out = append(out, Finding{filename, line, "stray comment outside a doc comment, directive, nolint reason or rationale header", text})
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Line < out[j].Line })
	return out, nil
}
