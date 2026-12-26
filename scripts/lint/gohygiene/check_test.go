package main

import (
	"strings"
	"testing"
)

func lines(fs []Finding) []int {
	var out []int
	for _, f := range fs {
		out = append(out, f.Line)
	}
	return out
}

func TestCheck(t *testing.T) {
	cases := []struct {
		name string
		src  string
		want []int
		hint string
	}{
		{"documented package is clean", "// Package p does a thing.\npackage p\n\n// Add sums.\nfunc Add(a, b int) int { return a + b }\n", nil, ""},
		{"license header before package", "// Copyright x\n\npackage p\n", nil, ""},
		{"build and generate directives", "//go:build linux\n\npackage p\n\n//go:generate echo hi\nvar X = 1\n\n// +build linux\n", nil, ""},
		{"embed directive", "package p\n\nimport _ \"embed\"\n\n//go:embed a.txt\nvar A string\n", nil, ""},
		{"nolint with reason", "package p\n\nfunc F() {\n\tg() //nolint:errcheck // best effort\n}\n\nfunc g() error { return nil }\n", nil, ""},
		{"struct field docs", "package p\n\n// T is a type.\ntype T struct {\n\t// A is a.\n\tA int\n\tB int // B is b.\n}\n", nil, ""},
		{"rationale header in a body", "package p\n\nfunc F() {\n\t// Why: the loop must not retry.\n\t// A second line of the reason.\n\tfor {\n\t}\n}\n", nil, ""},
		{"inline narration in a body", "package p\n\nfunc F() int {\n\tx := 1\n\t// increment x\n\tx++\n\treturn x\n}\n", []int{5}, "stray comment"},
		{"trailing narration", "package p\n\nfunc F() int {\n\treturn 1 // one\n}\n", []int{4}, "stray comment"},
		{"floating top level comment", "package p\n\nvar A = 1\n\n// orphan note\n\nvar B = 2\n", []int{5}, "stray comment"},
		{"bare nolint", "package p\n\nfunc F() {\n\tg() //nolint\n}\n\nfunc g() error { return nil }\n", []int{4}, "nolint"},
		{"nolint linter without reason", "package p\n\nfunc F() {\n\tg() //nolint:errcheck\n}\n\nfunc g() error { return nil }\n", []int{4}, "nolint"},
		{"nolint with empty reason", "package p\n\nfunc F() {\n\tg() //nolint:errcheck //\n}\n\nfunc g() error { return nil }\n", []int{4}, "nolint"},
		{"commented out code", "package p\n\nfunc F() {\n\t// x := compute(1)\n}\n", []int{4}, "commented-out code"},
		{"block comment narration", "package p\n\nfunc F() {\n\t/* narrate */\n}\n", []int{4}, "stray comment"},
		{"prose that is one word is narration not code", "package p\n\nfunc F() {\n\t// done\n}\n", []int{4}, "stray comment"},
		{"line directive does not shift the reported line", "package p\n\n//line gen.go:100\nfunc F() {\n\t// narrate\n}\n", []int{5}, "stray comment"},
		{"commented-out declaration before package", "// var debug = true\n\npackage p\n", []int{1}, "commented-out code"},
		{"example output marker", "package p\n\nfunc ExampleF() {\n\tprintln(1)\n\t// Output:\n\t// 1\n}\n", nil, ""},
		{"example unordered output marker", "package p\n\nfunc ExampleG() {\n\t// Unordered output:\n\t// a\n\t// b\n}\n", nil, ""},
		{"documented function-local type", "package p\n\nfunc F() {\n\t// T is local.\n\ttype T struct {\n\t\t// A is a.\n\t\tA int\n\t}\n\t_ = T{}\n}\n", nil, ""},
		{"output marker in an ordinary function is narration", "package p\n\nfunc F() {\n\t// Output: nothing\n\tx()\n}\n\nfunc x() {}\n", []int{4}, "stray comment"},
		{"example output after a blank comment line", "package p\n\nfunc ExampleH() {\n\tprintln(1)\n\t//\n\t// Output:\n\t// 1\n}\n", nil, ""},
		{"plural Examples function is not an example", "package p\n\nfunc Examples() {\n\t// Output:\n\t// 1\n}\n", []int{4, 5}, "stray comment"},
		{"method named Example is not an example", "package p\n\ntype T struct{}\n\nfunc (T) ExampleM() {\n\t// Output:\n\t// 1\n}\n", []int{6, 7}, "stray comment"},
		{"example with a parameter is not an example", "package p\n\nfunc ExampleP(a int) {\n\t// Output:\n\t// 1\n}\n", []int{4, 5}, "stray comment"},
		{"suffixed example output", "package p\n\nfunc ExampleT_method() {\n\t// Output:\n\t// 1\n}\n", nil, ""},
		{"bare nolint in an example output group", "package p\n\nfunc ExampleN() {\n\t// Output:\n\t//nolint\n}\n", []int{5}, "nolint"},
		{"block output comment touching the brace", "package p\n\nfunc ExampleB() {\n\t/* Output:\n\t1 */}\n", nil, ""},
		{"commented-out function before package", "// func F() {\n// }\n\npackage p\n", []int{1}, "commented-out code"},
		{"non-ASCII lower-case suffix is not an example", "package p\n\nfunc Exampleétoile() {\n\t// Output:\n\t// 1\n}\n", []int{4, 5}, "stray comment"},
		{"non-ASCII upper-case suffix is an example", "package p\n\nfunc ExampleÉtoile() {\n\t// Output:\n\t// 1\n}\n", nil, ""},
		{"canonical import comment", "// Package p does a thing.\npackage p // import \"example.com/p\"\n", nil, ""},
		{"canonical import block comment", "package p /* import \"example.com/p\" */\n", nil, ""},
		{"import comment away from the package clause", "package p\n\n// import \"example.com/p\"\n\nvar A int\n", []int{3}, "stray comment"},
		{"lint ignore with a reason", "package p\n\nfunc F() {\n\t//lint:ignore SA1019 the old call is required\n\tg()\n}\n\nfunc g() {}\n", nil, ""},
		{"lint file-ignore with a reason", "//lint:file-ignore U1000 generated shim\n\npackage p\n", nil, ""},
		{"lint ignore without a reason", "package p\n\nfunc F() {\n\t//lint:ignore SA1019\n\tg()\n}\n\nfunc g() {}\n", []int{4}, "lint:ignore"},
		{"commented-out declaration as a doc comment", "package p\n\n// func Old() {}\nfunc New() {}\n", []int{3}, "commented-out code"},
		{"commented-out statement as a doc comment", "package p\n\n// x := compute(1)\n// use(x)\nfunc New() {}\n", []int{3}, "commented-out code"},
		{"prose doc with a label is not code", "package p\n\n// Deprecated: New replaces it.\nfunc Old() {}\n", nil, ""},
		{"trailing field unit is not code", "package p\n\n// T is a type.\ntype T struct {\n\tAge int // (years)\n}\n", nil, ""},
		{"package doc with an indented example", "// Package p runs.\n//\n//\tfunc main() {}\npackage p\n", nil, ""},
		{"prose ahead of commented-out code before package", "// the old helper\n// func F() {\n// }\n\npackage p\n", []int{1, 2}, "stray comment"},
		{"cgo preamble", "package p\n\n// #include <stdio.h>\n// static int one(void) { return 1; }\nimport \"C\"\n", nil, ""},
		{"cgo preamble that reads as Go", "package p\n\n// DEFINE_THING(one);\nimport \"C\"\n", nil, ""},
		{"cgo preamble in an import group", "package p\n\nimport (\n\t// #include <stdio.h>\n\t\"C\"\n)\n", nil, ""},
		{"prose before package is not a doc", "// This file was moved here last week.\n\npackage p\n", []int{1}, "stray comment"},
		{"prose between a license and package", "// Copyright x\n\n// Moved here last week.\n\npackage p\n", []int{3}, "stray comment"},
		{"license block before package", "/*\nCopyright 2020 The Authors.\n\nUse is governed by a license.\n*/\n\n// Package p does a thing.\npackage p\n", nil, ""},
		{"SPDX line before package", "// SPDX-License-Identifier: MIT\n\npackage p\n", nil, ""},
		{"generated marker before package", "// Code generated by stringer; DO NOT EDIT.\n\npackage p\n", nil, ""},
		{"rationale before package", "// Why: built by hand, the generator drops the tag.\n\npackage p\n", nil, ""},
		{"commented-out code below a license", "// Copyright x\n// var debug = true\n\npackage p\n", []int{2}, "commented-out code"},
		{"commented-out code below a doc sentence", "package p\n\n// New makes a thing.\n// func Old() {}\nfunc New() {}\n", []int{4}, "commented-out code"},
		{"commented-out function between doc sentences", "package p\n\n// New makes a thing.\n// func Old() {\n// \tg()\n// }\n// It never fails.\nfunc New() {}\n", []int{4}, "commented-out code"},
		{"commented-out code below a package doc", "// Package p does a thing.\n// var debug = true\npackage p\n", []int{2}, "commented-out code"},
		{"commented-out code below a rationale header", "package p\n\nfunc F() {\n\t// Why: the loop must not retry.\n\t// var tries = 3\n\tfor {\n\t}\n}\n", []int{5}, "commented-out code"},
		{"commented-out statement below a doc sentence", "package p\n\n// New makes a thing.\n// x := compute(1)\n// use(x)\nfunc New() {}\n", []int{4}, "commented-out code"},
		{"doc sentence that ends in a call", "package p\n\n// New makes a thing. Release it with\n// Close()\nfunc New() {}\n", nil, ""},
		{"doc with an indented statement example", "package p\n\n// New makes a thing:\n//\n//\tx := New()\nfunc New() int { return 1 }\n", nil, ""},
		{"doc with an indented declaration example", "package p\n\n// New makes a thing:\n//\n//\tvar t = New()\n//\n// It never fails.\nfunc New() int { return 1 }\n", nil, ""},
		{"doc prose that opens with a keyword", "package p\n\n// New calls the\n// func given to it, and\n// type names stay.\nfunc New() {}\n", nil, ""},
		{"comment above a grouped import that holds C", "package p\n\n// the usual imports\nimport (\n\t\"C\"\n\t\"fmt\"\n)\n\nvar _ = fmt.Sprint\n", []int{3}, "stray comment"},
		{"cgo preamble of a group that holds only C", "package p\n\n// #include <stdio.h>\nimport (\n\t\"C\"\n)\n", nil, ""},
		{"comment above a group whose C import has its own preamble", "package p\n\n// the usual imports\nimport (\n\t// #include <stdio.h>\n\t\"C\"\n)\n", []int{3}, "stray comment"},
		{"comment above a plain import", "package p\n\n// for printing\nimport \"fmt\"\n\nvar _ = fmt.Sprint\n", []int{3}, "stray comment"},
		{"several findings sorted", "package p\n\nfunc F() {\n\t// a\n\t// b\n}\n", []int{4, 5}, "stray comment"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := Check("x.go", []byte(c.src))
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			g, w := lines(got), c.want
			if len(g) != len(w) {
				t.Fatalf("lines = %v, want %v (%v)", g, w, got)
			}
			for i := range g {
				if g[i] != w[i] {
					t.Fatalf("lines = %v, want %v", g, w)
				}
			}
			if c.hint != "" && !strings.Contains(got[0].Reason, c.hint) {
				t.Fatalf("reason %q lacks %q", got[0].Reason, c.hint)
			}
		})
	}
}

func TestCheckRejectsInvalidSyntax(t *testing.T) {
	if _, err := Check("bad.go", []byte("package p\nfunc (")); err == nil {
		t.Fatal("expected a parse error")
	}
}

func TestFindingString(t *testing.T) {
	if got := (Finding{"a.go", 3, "r", "t"}).String(); got != "a.go:3: r" {
		t.Fatalf("got %q", got)
	}
}
