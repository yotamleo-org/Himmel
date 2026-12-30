package blockeditlivesettings

import (
	"slices"
	"strings"
	"unicode"
)

type globber struct {
	fold     bool
	extended bool
}

type globKind int

const (
	globLit globKind = iota
	globAny
	globStar
	globSet
	globGroup
)

type globNode struct {
	kind globKind
	char rune
	set  func(rune) bool
	op   rune
	alts [][]globNode
}

func (m globber) match(pattern, s string) bool {
	nodes := m.parse([]rune(pattern))
	text := []rune(s)
	from := make([]bool, len(text)+1)
	from[0] = true
	return m.run(nodes, text, from)[len(text)]
}

func (m globber) same(a, b rune) bool {
	return a == b || m.fold && unicode.ToLower(a) == unicode.ToLower(b)
}

func (m globber) run(nodes []globNode, text []rune, from []bool) []bool {
	for _, n := range nodes {
		next := make([]bool, len(from))
		switch n.kind {
		case globStar:
			on := false
			for i, ok := range from {
				on = on || ok
				next[i] = on
			}
		case globGroup:
			next = m.group(n, text, from)
		case globLit, globAny, globSet:
			for i, c := range text {
				if from[i] && (n.kind == globAny || n.kind == globLit && m.same(n.char, c) || n.kind == globSet && m.inSet(n, c)) {
					next[i+1] = true
				}
			}
		}
		from = next
	}
	return from
}

func (m globber) inSet(n globNode, c rune) bool { return n.set(c) }

func (m globber) once(n globNode, text []rune, from []bool) []bool {
	next := make([]bool, len(from))
	for _, alt := range n.alts {
		for i, ok := range m.run(alt, text, from) {
			next[i] = next[i] || ok
		}
	}
	return next
}

func (m globber) group(n globNode, text []rune, from []bool) []bool {
	switch n.op {
	case '!':
		next := make([]bool, len(from))
		for i, ok := range from {
			if !ok {
				continue
			}
			start := make([]bool, len(from))
			start[i] = true
			hit := m.once(n, text, start)
			for j := i; j < len(next); j++ {
				next[j] = next[j] || !hit[j]
			}
		}
		return next
	case '@':
		return m.once(n, text, from)
	}
	all := m.once(n, text, from)
	if n.op != '?' {
		for {
			more := m.once(n, text, all)
			grown := false
			for i := range more {
				if more[i] && !all[i] {
					all[i], grown = true, true
				}
			}
			if !grown {
				break
			}
		}
	}
	if n.op != '+' {
		for i := range all {
			all[i] = all[i] || from[i]
		}
	}
	return all
}

func (m globber) parse(p []rune) []globNode {
	var out []globNode
	for i := 0; i < len(p); i++ {
		c := p[i]
		if m.extended && i+1 < len(p) && p[i+1] == '(' && strings.ContainsRune("@*?+!", c) {
			alts, end := splitGroup(p, i+2)
			if end < 0 {
				for _, c := range p[i:] {
					out = append(out, globNode{kind: globLit, char: c})
				}
				return out
			}
			n := globNode{kind: globGroup, op: c}
			for _, a := range alts {
				n.alts = append(n.alts, m.parse(a))
			}
			out = append(out, n)
			i = end
			continue
		}
		switch c {
		case '*':
			out = append(out, globNode{kind: globStar})
		case '?':
			out = append(out, globNode{kind: globAny})
		case '\\':
			if i+1 < len(p) {
				i++
			}
			out = append(out, globNode{kind: globLit, char: p[i]})
		case '[':
			set, end := m.bracket(p, i)
			if end < 0 {
				out = append(out, globNode{kind: globLit, char: c})
				continue
			}
			out = append(out, globNode{kind: globSet, set: set})
			i = end
		default:
			out = append(out, globNode{kind: globLit, char: c})
		}
	}
	return out
}

func splitGroup(p []rune, i int) ([][]rune, int) {
	var alts [][]rune
	depth, start, set := 0, i, -1
	for ; i < len(p); i++ {
		switch c := p[i]; {
		case c == '\\':
			i++
		case set >= 0:
			if c == ']' && i > set {
				set = -1
			}
		case c == '[':
			set = i + 1
			if set < len(p) && (p[set] == '!' || p[set] == '^') {
				set++
			}
		case c == '(':
			depth++
		case c == ')':
			if depth == 0 {
				return append(alts, p[start:i]), i
			}
			depth--
		case c == '|' && depth == 0:
			alts = append(alts, p[start:i])
			start = i + 1
		}
	}
	return nil, -1
}

var classes = map[string]func(rune) bool{
	"alpha": unicode.IsLetter,
	"digit": func(r rune) bool { return r >= '0' && r <= '9' },
	"alnum": func(r rune) bool { return unicode.IsLetter(r) || unicode.IsDigit(r) },
	"upper": unicode.IsUpper,
	"lower": unicode.IsLower,
	"space": unicode.IsSpace,
	"blank": func(r rune) bool { return r == ' ' || r == '\t' },
	"punct": func(r rune) bool {
		return r > ' ' && r < 0x7f && !unicode.IsLetter(r) && !unicode.IsDigit(r)
	},
	"cntrl":  unicode.IsControl,
	"print":  unicode.IsPrint,
	"graph":  func(r rune) bool { return unicode.IsPrint(r) && r != ' ' },
	"xdigit": func(r rune) bool { return strings.ContainsRune("0123456789abcdefABCDEF", r) },
	"word":   func(r rune) bool { return r == '_' || unicode.IsLetter(r) || unicode.IsDigit(r) },
	"ascii":  func(r rune) bool { return r < 0x80 },
}

func (m globber) bracket(p []rune, i int) (func(rune) bool, int) {
	i++
	not := i < len(p) && (p[i] == '!' || p[i] == '^')
	if not {
		i++
	}
	var tests []func(rune) bool
	for first := true; ; first = false {
		if i >= len(p) {
			return nil, -1
		}
		c := p[i]
		if c == ']' && !first {
			break
		}
		if c == '[' && i+1 < len(p) && strings.ContainsRune(":.=", p[i+1]) {
			kind := p[i+1]
			end := slices.Index(p[i+2:], kind)
			for end >= 0 && (i+3+end >= len(p) || p[i+3+end] != ']') {
				more := slices.Index(p[i+3+end:], kind)
				if more < 0 {
					end = -1
					break
				}
				end += 1 + more
			}
			if end >= 0 {
				name := string(p[i+2 : i+2+end])
				i += end + 4
				if kind == ':' {
					if f := classes[name]; f != nil {
						tests = append(tests, f)
					}
				} else if r := []rune(name); len(r) == 1 {
					tests = append(tests, func(x rune) bool { return x == r[0] })
				}
				continue
			}
		}
		if c == '\\' && i+1 < len(p) {
			i++
			c = p[i]
		}
		i++
		lo, hi := c, c
		if i+1 < len(p) && p[i] == '-' && p[i+1] != ']' {
			hi = p[i+1]
			i += 2
			if hi == '\\' && i < len(p) {
				hi = p[i]
				i++
			}
		}
		tests = append(tests, func(x rune) bool { return x >= lo && x <= hi })
	}
	set := func(r rune) bool {
		hit := slices.ContainsFunc(tests, func(f func(rune) bool) bool {
			return f(r) || m.fold && (f(unicode.ToLower(r)) || f(unicode.ToUpper(r)))
		})
		return hit != not
	}
	return set, i
}
