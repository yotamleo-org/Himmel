package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"os"
	"sort"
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
	add := func(name string, n ast.Node) {
		if c := complexity(n); c > maxComplexity {
			out = append(out, function{name, fset.PositionFor(n.Pos(), false).Line, c})
		}
	}
	for _, d := range file.Decls {
		switch d := d.(type) {
		case *ast.FuncDecl:
			name := d.Name.Name
			if d.Recv != nil {
				name = types.ExprString(d.Recv.List[0].Type) + "." + name
			}
			add(name, d)
		case *ast.GenDecl:
			for _, s := range d.Specs {
				v, ok := s.(*ast.ValueSpec)
				if !ok {
					continue
				}
				for i, value := range v.Values {
					ast.Inspect(value, func(n ast.Node) bool {
						lit, ok := n.(*ast.FuncLit)
						if ok {
							add("the function in "+v.Names[i].Name, lit)
						}
						return !ok
					})
				}
			}
		}
	}
	return out, nil
}

func complexity(root ast.Node) int {
	total := 1
	ast.Inspect(root, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.IfStmt, *ast.ForStmt, *ast.RangeStmt:
			total++
		case *ast.CaseClause:
			if n.List != nil {
				total++
			}
		case *ast.CommClause:
			if n.Comm != nil {
				total++
			}
		case *ast.BinaryExpr:
			if n.Op == token.LAND || n.Op == token.LOR {
				total++
			}
		}
		return true
	})
	return total
}

// tooComplex describes each function of c above maxComplexity that no base version has with at least that complexity; one older function allows one.
func tooComplex(c change) ([]string, error) {
	tip, err := complexFunctions(c.tip)
	if err != nil {
		return nil, err
	}
	old := make([]bool, len(tip))
	for _, b := range c.bases {
		before, err := complexFunctions(b)
		if err != nil {
			continue
		}
		sort.Slice(before, func(i, j int) bool { return before[i].complexity < before[j].complexity })
		for i, f := range tip {
			for j, was := range before {
				if was.name == f.name && was.complexity >= f.complexity {
					old[i] = true
					before = append(before[:j], before[j+1:]...)
					break
				}
			}
		}
	}
	var out []string
	for i, f := range tip {
		if !old[i] {
			out = append(out, fmt.Sprintf("%s:%d: %s has a complexity of %d, the limit is %d and an older function above it may not grow", c.label, f.line, f.name, f.complexity, maxComplexity))
		}
	}
	return out, nil
}
