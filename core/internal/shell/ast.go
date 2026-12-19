package shell

import (
	"io"
	"slices"

	"mvdan.cc/sh/v3/syntax"
	"mvdan.cc/sh/v3/syntax/typedjson"
)

// WriteAST consumes a freshly parsed file. The station's shfmt v3.14.1
// predates two position fields and splits unquoted literals at the first
// live '['. Keep that wire format here, away from the native guard model.
// Recheck this compatibility step whenever either parser pin changes.
func WriteAST(w io.Writer, file *syntax.File) error {
	heredocs := make(map[*syntax.Word]bool)
	for node := range syntax.Preorder(file) {
		switch n := node.(type) {
		case *syntax.Redirect:
			n.ClosePos = syntax.Pos{}
			if n.Hdoc != nil {
				heredocs[n.Hdoc] = true
			}
		case *syntax.CaseItem:
			n.Lparen = syntax.Pos{}
		case *syntax.Word:
			if heredocs[n] {
				continue
			}
			for i := len(n.Parts) - 1; i >= 0; i-- {
				lit, ok := n.Parts[i].(*syntax.Lit)
				if !ok {
					continue
				}
				if at := bracket(lit.Value); at > 0 {
					p := lit.Pos()
					mid := syntax.NewPos(p.Offset()+uint(at), p.Line(), p.Col()+uint(at))
					tail := &syntax.Lit{ValuePos: mid, ValueEnd: lit.ValueEnd, Value: lit.Value[at:]}
					lit.Value, lit.ValueEnd = lit.Value[:at], mid
					n.Parts = slices.Insert(n.Parts, i+1, syntax.WordPart(tail))
				}
			}
		}
	}
	return typedjson.EncodeOptions{Indent: "\t"}.Encode(w, file)
}

func bracket(s string) int {
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\':
			i++
		case '[':
			return i
		}
	}
	return -1
}
