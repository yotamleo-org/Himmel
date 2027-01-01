package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"os"
)

const maxComplexity = 30

type function struct {
	name       string
	line       int
	complexity int
}

// complexFunctions returns the functions above maxComplexity: 1, and 1 more for each if, loop, case, && and ||.
func complexFunctions(path string) ([]function, error) {
	src, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, path, src, 0)
	if err != nil {
		return nil, err
	}
	var out []function
	for _, d := range file.Decls {
		fn, ok := d.(*ast.FuncDecl)
		if !ok {
			continue
		}
		f := function{fn.Name.Name, fset.PositionFor(fn.Pos(), false).Line, 1}
		if fn.Recv != nil {
			f.name = types.ExprString(fn.Recv.List[0].Type) + "." + f.name
		}
		ast.Inspect(fn, func(n ast.Node) bool {
			switch n := n.(type) {
			case *ast.IfStmt, *ast.ForStmt, *ast.RangeStmt:
				f.complexity++
			case *ast.CaseClause:
				if n.List != nil {
					f.complexity++
				}
			case *ast.CommClause:
				if n.Comm != nil {
					f.complexity++
				}
			case *ast.BinaryExpr:
				if n.Op == token.LAND || n.Op == token.LOR {
					f.complexity++
				}
			}
			return true
		})
		if f.complexity > maxComplexity {
			out = append(out, f)
		}
	}
	return out, nil
}

// tooComplex describes each function of c above maxComplexity that no base version holds with at least that complexity.
func tooComplex(c change) ([]string, error) {
	tip, err := complexFunctions(c.tip)
	if err != nil {
		return nil, err
	}
	before := map[string]int{}
	for _, b := range c.bases {
		if old, err := complexFunctions(b); err == nil {
			for _, f := range old {
				before[f.name] = max(before[f.name], f.complexity)
			}
		}
	}
	var out []string
	for _, f := range tip {
		if f.complexity > before[f.name] {
			out = append(out, fmt.Sprintf("%s:%d: %s has a complexity of %d, the limit is %d and an older function above it may not grow", c.label, f.line, f.name, f.complexity, maxComplexity))
		}
	}
	return out, nil
}
