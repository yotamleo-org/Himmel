// Package parse extracts the commands, words, redirects and here-documents of
// one Bash command line from its mvdan.cc/sh/v3 syntax tree.
package parse

import (
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// Lit is lexical only. Globs, tildes and braces can still expand. Pos and End are byte offsets.
type Word struct {
	Lit *string `json:"lit"`
	Pos uint    `json:"pos"`
	End uint    `json:"end"`
}

// Heredoc is a here-document body. It is data, but command substitutions in
// an unquoted body still run, so Lit is nil when the body has any expansion.
type Heredoc struct {
	Lit *string `json:"lit"`
	Pos uint    `json:"pos"`
	End uint    `json:"end"`
}

type Redirect struct {
	Op   string   `json:"op"`
	N    *string  `json:"n"`
	Word *Word    `json:"word"`
	Hdoc *Heredoc `json:"hdoc"`
}

type Command struct {
	Assigns []string `json:"assigns"`
	Args    []Word   `json:"args"`
}

// Model flattens simple commands and redirects in pre-order, the order
// in which `jq '..'` visits shfmt's typed JSON of the same source.
type Model struct {
	Commands  []Command  `json:"commands"`
	Redirects []Redirect `json:"redirects"`
}

func Parse(src string) (*syntax.File, error) {
	return syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(src), "")
}

func Extract(src string) (Model, error) {
	f, err := Parse(src)
	if err != nil {
		return Model{}, err
	}
	return ExtractFile(f), nil
}

func ExtractFile(f *syntax.File) Model {
	m := Model{Commands: []Command{}, Redirects: []Redirect{}}
	syntax.Walk(f, func(node syntax.Node) bool {
		switch n := node.(type) {
		case *syntax.Stmt:
			for _, r := range n.Redirs {
				m.Redirects = append(m.Redirects, redirect(r))
			}
		case *syntax.CallExpr:
			m.Commands = append(m.Commands, command(n))
		}
		return true
	})
	return m
}

func command(c *syntax.CallExpr) Command {
	out := Command{Assigns: []string{}, Args: []Word{}}
	for _, a := range c.Assigns {
		if a.Name != nil {
			out.Assigns = append(out.Assigns, a.Name.Value)
		}
	}
	for _, w := range c.Args {
		out.Args = append(out.Args, word(w))
	}
	return out
}

func redirect(r *syntax.Redirect) Redirect {
	out := Redirect{Op: r.Op.String()}
	if r.N != nil {
		n := r.N.Value
		out.N = &n
	}
	if r.Word != nil {
		w := word(r.Word)
		out.Word = &w
	}
	if r.Hdoc != nil {
		out.Hdoc = &Heredoc{Lit: heredocLit(r.Hdoc), Pos: r.Hdoc.Pos().Offset(), End: r.Hdoc.End().Offset()}
	}
	return out
}

func word(w *syntax.Word) Word {
	return Word{Lit: WordLit(w), Pos: w.Pos().Offset(), End: w.End().Offset()}
}

func WordLit(w *syntax.Word) *string {
	var b strings.Builder
	for _, p := range w.Parts {
		switch p := p.(type) {
		case *syntax.Lit:
			b.WriteString(unescapeBare(p.Value))
		case *syntax.SglQuoted:
			if p.Dollar {
				return nil
			}
			b.WriteString(p.Value)
		case *syntax.DblQuoted:
			if p.Dollar {
				return nil
			}
			for _, q := range p.Parts {
				lit, ok := q.(*syntax.Lit)
				if !ok {
					return nil
				}
				b.WriteString(unescapeDouble(lit.Value))
			}
		default:
			return nil
		}
	}
	s := b.String()
	return &s
}

func heredocLit(w *syntax.Word) *string {
	var b strings.Builder
	for _, p := range w.Parts {
		lit, ok := p.(*syntax.Lit)
		if !ok {
			return nil
		}
		b.WriteString(lit.Value)
	}
	s := b.String()
	return &s
}

func unescapeBare(s string) string {
	if !strings.Contains(s, `\`) {
		return s
	}
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '\\' || i+1 >= len(s) {
			b.WriteByte(s[i])
			continue
		}
		i++
		if s[i] != '\n' {
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

func unescapeDouble(s string) string {
	if !strings.Contains(s, `\`) {
		return s
	}
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '\\' || i+1 >= len(s) {
			b.WriteByte(s[i])
			continue
		}
		switch s[i+1] {
		case '$', '`', '"', '\\':
			i++
			b.WriteByte(s[i])
		case '\n':
			i++
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}
