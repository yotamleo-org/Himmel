// Package shell models Bash syntax for guards without executing expansions.
// The wire format is scripts/hooks/lib/bash-ast.jq's ba::model.
package shell

import (
	"fmt"
	"io"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

func Parse(r io.Reader) (*syntax.File, error) {
	return syntax.NewParser(syntax.Variant(syntax.LangBash), syntax.KeepComments(true)).Parse(r, "")
}

type Statement struct {
	Kind       string     `json:"k"`
	Background bool       `json:"bg"`
	Negated    bool       `json:"neg"`
	Redirs     []Redirect `json:"redirs"`
	Cmd        *Command   `json:"cmd"`
}

// A nil slice denotes an absent field. Present, empty bodies must encode as [].
type Command struct {
	Kind    string        `json:"k"`
	Type    string        `json:"t,omitempty"`
	Argv    []Word        `json:"argv,omitzero"`
	Assigns []Assignment  `json:"assigns,omitzero"`
	X       *Statement    `json:"x,omitempty"`
	Y       *Statement    `json:"y,omitempty"`
	Body    []Statement   `json:"body,omitzero"`
	Bodies  [][]Statement `json:"bodies,omitzero"`
	Words   []Word        `json:"words,omitzero"`
	Posix   *bool         `json:"posix,omitempty"`
}

type Assignment struct {
	Name  string `json:"name"`
	Word  *Word  `json:"w"`
	Array []Word `json:"arr"`
}

type Redirect struct {
	Op   string   `json:"op"`
	FD   *string  `json:"fd"`
	Word *Word    `json:"w"`
	Here *Heredoc `json:"hdoc"`
}

type Heredoc struct {
	Literal bool    `json:"lit"`
	Text    *string `json:"text"`
	Words   []Word  `json:"words"`
}

type Env struct {
	Home      string
	HomeTaint bool
}

type model struct {
	Env
	pwdTaint bool
}

// Model applies the positions() taint rule from scripts/lib/bash-ast.sh
// in addition to any HOME taint inherited from an enclosing command.
func Model(file *syntax.File, env Env) ([]Statement, error) {
	m := model{Env: env}
	if err := m.inspect(file); err != nil {
		return nil, err
	}
	return m.statements(file.Stmts), nil
}

// inspect mirrors assert_known and the whole-file taint scan. The parameter
// name itself is exempt, but fallback text, subscripts and comments count.
func (m *model) inspect(file *syntax.File) error {
	var param *syntax.Lit
	for node := range syntax.Preorder(file) {
		var text string
		switch n := node.(type) {
		case *syntax.BinaryCmd:
			if binaryKinds[n.Op] == "" {
				return fmt.Errorf("bash-ast: unknown binary operator %d", n.Op)
			}
		case *syntax.ParamExp:
			param = n.Param
		case *syntax.Lit:
			if n != param {
				text = n.Value
			}
		case *syntax.SglQuoted:
			text = n.Value
		case *syntax.Comment:
			text = n.Text
		case *syntax.File, *syntax.Stmt, *syntax.Assign, *syntax.Redirect, *syntax.ArrayExpr, *syntax.ArrayElem, *syntax.CaseItem,
			*syntax.CallExpr, *syntax.IfClause, *syntax.WhileClause, *syntax.ForClause, *syntax.CaseClause, *syntax.Block, *syntax.Subshell,
			*syntax.FuncDecl, *syntax.ArithmCmd, *syntax.TestClause, *syntax.DeclClause, *syntax.LetClause, *syntax.TimeClause,
			*syntax.CoprocClause, *syntax.WordIter, *syntax.CStyleLoop, *syntax.Word, *syntax.DblQuoted, *syntax.CmdSubst, *syntax.ArithmExp,
			*syntax.ProcSubst, *syntax.ExtGlob, *syntax.BinaryArithm, *syntax.UnaryArithm, *syntax.ParenArithm, *syntax.BinaryTest, *syntax.UnaryTest, *syntax.ParenTest:
		default:
			return fmt.Errorf("bash-ast: unknown node kind %T", node)
		}
		m.pwdTaint = m.pwdTaint || strings.Contains(text, "PWD")
		m.HomeTaint = m.HomeTaint || strings.Contains(text, "HOME") || m.Home == ""
	}
	return nil
}

func (m model) statements(list []*syntax.Stmt) []Statement {
	out := make([]Statement, len(list))
	for i, s := range list {
		out[i] = *m.statement(s)
	}
	return out
}

func (m model) statement(s *syntax.Stmt) *Statement {
	out := &Statement{Kind: "stmt", Background: s.Background, Negated: s.Negated, Redirs: []Redirect{}}
	for _, r := range s.Redirs {
		d := Redirect{Op: r.Op.String(), Word: m.word(r.Word)}
		if r.N != nil {
			d.FD = &r.N.Value
		}
		if h := r.Hdoc; h != nil {
			d.Here = &Heredoc{Literal: true, Words: []Word{*m.word(h)}}
			var b strings.Builder
			for _, p := range h.Parts {
				lit, ok := p.(*syntax.Lit)
				if !ok {
					d.Here.Literal = false
					break
				}
				b.WriteString(lit.Value)
			}
			if d.Here.Literal {
				d.Here.Text = new(b.String())
			}
		}
		out.Redirs = append(out.Redirs, d)
	}
	if s.Cmd != nil {
		out.Cmd = m.command(s.Cmd)
	}
	return out
}

func (m model) words(ws []*syntax.Word) []Word {
	out := make([]Word, len(ws))
	for i, w := range ws {
		out[i] = *m.word(w)
	}
	return out
}

func (m model) nestedWords(node syntax.Node, loop bool) []Word {
	out := []Word{}
	for n := range syntax.Preorder(node) {
		switch w := n.(type) {
		case *syntax.Word:
			out = append(out, *m.word(w))
		case *syntax.DblQuoted:
			// The C-style loop selector reads every object with Parts, including quotes.
			if loop && len(w.Parts) > 0 {
				out = append(out, *m.word(&syntax.Word{Parts: w.Parts}))
			}
		}
	}
	return out
}

var binaryKinds = map[syntax.BinCmdOperator]string{
	syntax.AndStmt: "and", syntax.OrStmt: "or", syntax.Pipe: "pipe", syntax.PipeAll: "pipe",
}

func (m model) command(cmd syntax.Command) *Command {
	c := &Command{Kind: "compound", Words: []Word{}, Bodies: [][]Statement{}}
	switch n := cmd.(type) {
	case *syntax.CallExpr:
		c = &Command{Kind: "call", Argv: m.words(n.Args), Assigns: []Assignment{}}
		for _, a := range n.Assigns {
			as := Assignment{Name: a.Name.Value, Word: m.word(a.Value), Array: []Word{}}
			if a.Array != nil {
				for _, e := range a.Array.Elems {
					if e.Value != nil {
						as.Array = append(as.Array, *m.word(e.Value))
					}
				}
			}
			c.Assigns = append(c.Assigns, as)
		}
	case *syntax.BinaryCmd:
		kind := binaryKinds[n.Op]
		return &Command{Kind: kind, X: m.statement(n.X), Y: m.statement(n.Y)}
	case *syntax.Subshell:
		return &Command{Kind: "sub", Body: m.statements(n.Stmts)}
	case *syntax.Block:
		return &Command{Kind: "block", Body: m.statements(n.Stmts)}
	case *syntax.IfClause:
		c.Type = "IfClause"
		for ; n != nil; n = n.Else {
			c.Bodies = append(c.Bodies, m.statements(n.Cond), m.statements(n.Then))
		}
	case *syntax.WhileClause:
		c.Type = "WhileClause"
		c.Bodies = [][]Statement{m.statements(n.Cond), m.statements(n.Do)}
	case *syntax.ForClause:
		c.Type = "ForClause"
		c.Bodies = [][]Statement{m.statements(n.Do)}
		if loop, ok := n.Loop.(*syntax.WordIter); ok {
			c.Words = m.words(loop.Items)
		} else {
			c.Words = m.nestedWords(n.Loop, true)
		}
	case *syntax.CaseClause:
		c.Type = "CaseClause"
		c.Words = append(c.Words, *m.word(n.Word))
		for _, i := range n.Items {
			c.Words = append(c.Words, m.words(i.Patterns)...)
			c.Bodies = append(c.Bodies, m.statements(i.Stmts))
		}
	case *syntax.FuncDecl:
		c.Type = "FuncDecl"
		c.Bodies = [][]Statement{{*m.statement(n.Body)}}
	case *syntax.TimeClause:
		c = &Command{Kind: "wrap", Type: "TimeClause", Posix: &n.PosixFormat, Body: []Statement{}}
		if n.Stmt != nil {
			c.Body = append(c.Body, *m.statement(n.Stmt))
		}
	case *syntax.CoprocClause:
		return &Command{Kind: "wrap", Type: "CoprocClause", Posix: new(false), Body: []Statement{*m.statement(n.Stmt)}}
	case *syntax.ArithmCmd, *syntax.TestClause, *syntax.DeclClause, *syntax.LetClause:
		return &Command{Kind: "other", Type: strings.TrimPrefix(fmt.Sprintf("%T", n), "*syntax."), Words: m.nestedWords(n, false)}
	}
	return c
}
