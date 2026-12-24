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
	if got := (Finding{"a.go", 3, "r"}).String(); got != "a.go:3: r" {
		t.Fatalf("got %q", got)
	}
}
