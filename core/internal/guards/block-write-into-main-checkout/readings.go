package maincheckout

import (
	"slices"
	"strings"
)

type reading struct {
	text        string
	encodeLines bool
}

func (g *guard) readings() []reading {
	blank, _ := g.blankHeredocs(g.cmd, false)
	list := []reading{{blank, false}}
	if nc := g.stripComments(blank); nc != blank {
		list = append(list, reading{nc, false})
	}
	nested, rare := g.blankHeredocs(g.cmd, true)
	if strings.Contains(nested, "\n") {
		list = append(list, reading{nested, true})
		if nc := g.stripComments(nested); nc != nested {
			list = append(list, reading{nc, true})
		}
	}
	if rare {
		if keep := slices.DeleteFunc(slices.Clone(list), func(r reading) bool { return !r.encodeLines }); len(keep) > 0 {
			list = keep
		}
	}
	for _, r := range slices.Clone(list) {
		if pe := g.flattenExpansions(r.text); pe != r.text {
			list = append(list, reading{pe, r.encodeLines})
		}
	}
	for _, r := range slices.Clone(list) {
		flat, clean := g.flattenAssigns(r.text)
		if clean {
			flat = g.maskClauses(flat, r.text)
		}
		if flat != r.text {
			list = append(list, reading{flat, r.encodeLines})
		}
	}
	return list
}

func (g *guard) flattenExpansions(t string) string {
	if !strings.Contains(t, "${") || !anyOf(t, `"'`) {
		return t
	}
	var o strings.Builder
	quote := false
	for k := 0; k < len(t); {
		c := g.ch(t, k)
		if c == `\` {
			two := g.chars(t, k, 2)
			o.WriteString(two)
			k += len(two)
			continue
		}
		if c == "$" && at(t, k+1) == '{' {
			d, j := 1, k+2
			for j < len(t) && d > 0 {
				switch t[j] {
				case '\\':
					j++
				case '"', '\'':
					quote = true
				case '{':
					d++
				case '}':
					d--
				}
				j++
			}
			if d != 0 {
				o.WriteString(t[k:])
				break
			}
			o.WriteString("${p}")
			k = j
			continue
		}
		o.WriteString(c)
		k += len(c)
	}
	if quote {
		return o.String()
	}
	return t
}

func (g *guard) stripComments(t string) string {
	if !g.mayComment(t) {
		return t
	}
	hdok := !g.matches(arithOpenPat, t) && !strings.Contains(t, "$[")
	type pending struct {
		word        string
		dash, plain bool
	}
	var hd []pending
	var o strings.Builder
	st := "C"
	pop := func() { st = st[:len(st)-1] }
	prev := ""
	run := 0
	n := len(t)
	for k := 0; k < n; {
		c := g.ch(t, k)
		top := at(st, len(st)-1)
		if top == 'S' || top == 'A' {
			if top == 'A' && c == `\` {
				two := g.chars(t, k, 2)
				o.WriteString(two)
				k += len(two)
				continue
			}
			o.WriteString(c)
			k += len(c)
			if c == "'" {
				pop()
			}
			prev = "w"
			continue
		}
		if c == `\` {
			two := g.chars(t, k, 2)
			o.WriteString(two)
			k += len(two)
			prev = "w"
			run = 0
			continue
		}
		if top == 'D' && c != `"` && c != "$" && c != "`" {
			o.WriteString(c)
			k += len(c)
			continue
		}
		nx := at(t, k+1)
		switch c {
		case "$":
			switch {
			case nx == '(' && at(t, k+2) == '(':
				st += "RR"
				o.WriteString("$((")
				k += 3
				prev = "w"
				run = 0
			case nx == '(':
				st += "c"
				o.WriteString("$(")
				k += 2
				prev = "("
				run = 0
			case nx == '{':
				st += "P"
				o.WriteString("${")
				k += 2
				prev = "w"
				run = 0
			default:
				o.WriteString(c)
				k++
				prev = "w"
				run++
			}
			continue
		case "`":
			if top == 'B' {
				pop()
				prev = "w"
			} else {
				st += "B"
				prev = ""
			}
			o.WriteString(c)
			k++
			run = 0
			continue
		case `"`:
			if top == 'D' {
				pop()
			} else {
				st += "D"
			}
			o.WriteString(c)
			k++
			prev = "w"
			run = 0
			continue
		case "'":
			if run%2 == 1 {
				st += "A"
			} else {
				st += "S"
			}
			o.WriteString(c)
			k++
			prev = "w"
			run = 0
			continue
		}
		run = 0
		if top == 'P' || top == 'R' {
			switch {
			case top == 'P' && c == "{", top == 'R' && c == "(":
				st += string(top)
			case top == 'P' && c == "}", top == 'R' && c == ")":
				pop()
			}
			o.WriteString(c)
			k += len(c)
			prev = "w"
			continue
		}
		switch c {
		case "#":
			if oneOf(prev, "", " ", "\t", "\n", ";", "&", "|", "(", ")", "<", ">") {
				for k < n && t[k] != '\n' {
					k++
				}
				continue
			}
			prev = "w"
		case "(":
			st += "p"
			prev = "("
		case ")":
			switch top {
			case 'c':
				pop()
				prev = "w"
			case 'p':
				pop()
				prev = ")"
			default:
				prev = ")"
			}
		case "<":
			back := at(t, k-1)
			if k == 0 {
				back = at(t, n-1)
			}
			if hdok && nx == '<' && at(t, k+2) != '<' && back != '<' {
				j := k + 2
				dash := at(t, j) == '-'
				if dash {
					j++
				}
				for at(t, j) == ' ' || at(t, j) == '\t' {
					j++
				}
				start := j
				for j < n {
					x := g.ch(t, j)
					if g.isSpace(x) || oneOf(x, ";", "&", "|", "(", ")", "<", ">") {
						break
					}
					j += len(x)
				}
				w := t[start:j]
				word := drop(w, `'"\`)
				if strings.Count(w, "'")%2 == 0 && strings.Count(w, `"`)%2 == 0 && word != "" {
					hd = append(hd, pending{word, dash, g.matches(hereWordPat, w)})
					o.WriteString(t[k:j])
					k = j
					prev = "w"
					continue
				}
			}
			prev = c
		case "\n":
			prev = c
			if len(hd) > 0 {
				j := k + 1
				body := ""
				found := true
				for _, h := range hd {
					found = false
					for j < n {
						line := before(t[j:], "\n")
						j += len(line) + 1
						chk := line
						if h.dash {
							chk = strings.TrimLeft(chk, "\t")
						}
						if chk == h.word {
							body += line + "\n"
							found = true
							break
						}
						if h.plain {
							body += line + "\n"
						}
					}
					if !found {
						break
					}
				}
				hd = nil
				if found {
					if j > n {
						body = body[:len(body)-1]
						j = n
					}
					o.WriteString(c)
					o.WriteString(body)
					k = j
					continue
				}
			}
		case " ", "\t", ";", "&", "|", ">":
			prev = c
		default:
			prev = "w"
		}
		o.WriteString(c)
		k += len(c)
	}
	return o.String()
}

func (g *guard) mayComment(t string) bool {
	if strings.HasPrefix(t, "#") {
		return true
	}
	for i := 1; i < len(t); i++ {
		if t[i] == '#' {
			c := g.lastChar(t[:i])
			if g.isSpace(c) || oneOf(c, ";", "&", "|", "(", ")", "<", ">", "`") {
				return true
			}
		}
	}
	return false
}

func (g *guard) spanEnd(text string, j int, op byte) int {
	cl := byte(']')
	if op == '{' {
		cl = '}'
	}
	d := 1
	var s scanner
	for j < len(text) {
		c := g.ch(text, j)
		if c == "$" && at(text, j+1) == '(' && s.live() {
			j = g.substEnd(text, j+2) + 1
			s.dollar = false
			continue
		}
		s.step(c)
		if s.active {
			switch {
			case c == string(cl):
				d--
				if d <= 0 {
					return j
				}
			case c == "[" && op == '[':
				d++
			case c == "$" && op == '{' && s.dollar && at(text, j+1) == '{':
				s.step("{")
				d++
				j += 2
				continue
			}
		}
		j += len(c)
	}
	return j
}

func (g *guard) flattenAssigns(t string) (flat string, clean bool) {
	if !strings.Contains(t, "$((") && !strings.Contains(t, "=(") && !strings.Contains(t, "${") &&
		!strings.Contains(t, "$[") && !strings.Contains(t, "\\\n") {
		return t, true
	}
	clean = true
	n := len(t)
	o := ""
	var b strings.Builder
	var s scanner
	put := func(x string) { b.WriteString(x) }
	for i := 0; i < n; {
		c := g.ch(t, i)
		if s.live() {
			if c == `\` && at(t, i+1) == '\n' {
				clean = false
				i += 2
				continue
			}
			st := -1
			if c == "$" && strings.HasPrefix(t[i+1:], "((") {
				st = i + 2
			} else if c == "(" && s.quote == 0 {
				o = b.String()
				if strings.HasSuffix(o, "=") && g.matches(assignTailPat, g.lastChars(o, 64)) {
					st = i + 1
				}
			}
			if st >= 0 {
				end := g.substEnd(t, st)
				s.dollar = false
				if end >= n {
					return t, clean
				}
				clean = false
				put("0")
				i = end + 1
				continue
			}
			if c == "$" && !s.dollar && (at(t, i+1) == '{' || at(t, i+1) == '[') {
				inDouble := s.quote == '"'
				end := g.spanEnd(t, i+2, t[i+1])
				s.dollar = false
				switch {
				case end < n && inDouble && anyOf(t[i:end+1], "'\"`"):
					clean = false
				case end < n:
					span := t[i : end+1]
					if len(span) >= 3 && span[1] == '{' && strings.IndexByte(" \t\n|", span[2]) >= 0 {
						body := i + 2
						if span[2] == '|' {
							body++
						}
						clean = false
						put("$(" + t[min(body, end):end] + ")")
						i = end + 1
						continue
					}
					if anyOf(span, "|;&()<>\n") {
						if anyOf(span, "'\"\\()#`\n") {
							clean = false
						}
						put("$_")
						i = end + 1
						continue
					}
				default:
					clean = false
					if anyOf(t[i:], "|;&()<>\n") && g.stripComments(t) == t {
						g.deny("unclosed-expansion", g.chars(t, i, 40), "", "")
					}
				}
			}
		}
		s.step(c)
		put(c)
		i += len(c)
	}
	return b.String(), clean
}

func (g *guard) lastChars(s string, n int) string {
	i := len(s)
	for ; n > 0 && i > 0; n-- {
		i -= len(g.lastChar(s[:i]))
	}
	return s[i:]
}

func (g *guard) maskClauses(t, original string) string {
	if flatStopSet.has(lowerASCII(original)) {
		return t
	}
	var out, seg strings.Builder
	var s scanner
	prev := ""
	for i := 0; i <= len(t); {
		c := g.ch(t, i)
		if i < len(t) {
			s.step(c)
			if !s.active || s.quote != 0 {
				seg.WriteString(c)
				i += len(c)
				continue
			}
			ends := false
			switch c {
			case ";", "\n":
				ends = true
			case "&":
				ends = prev != "<" && prev != ">"
			case "|":
				ends = prev != ">"
			}
			if !ends {
				if !g.isSpace(c) {
					prev = c
				}
				seg.WriteString(c)
				i += len(c)
				continue
			}
		}
		if g.maskable(seg.String()) {
			out.WriteString(" :")
		} else {
			out.WriteString(seg.String())
		}
		out.WriteString(c)
		seg.Reset()
		prev = c
		i += max(1, len(c))
	}
	return out.String()
}

func fields(s string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return r == ' ' || r == '\t' || r == '\n' })
}

func (g *guard) maskable(seg string) bool {
	if !g.matches(maskablePat, seg) {
		return false
	}
	lower := lowerASCII(seg)
	for _, w := range fields(lower) {
		if strings.Contains(maskKeepWords, " "+w+" ") {
			return false
		}
	}
	if !strings.Contains(lower, "git") {
		return true
	}
	state := 1
	for _, w := range fields(seg) {
		switch state {
		case 1:
			if lowerASCII(w) != "git" {
				return false
			}
			state = 2
		case 2:
			switch {
			case w == "-C":
				state = 3
			case oneOf(w, "--no-pager", "-P", "-p"):
			case strings.Contains(maskGitReadWords, " "+w+" "):
				state = 4
			default:
				return false
			}
		case 3:
			state = 2
		}
	}
	return state == 4
}

func (g *guard) stripAssigns(t string) string {
	n := len(t)
	i := 0
	for {
		rest := t[i:]
		for at(t, i) == ' ' || at(t, i) == '\t' {
			i++
		}
		j := i
		if !g.nameStart(g.ch(t, j)) {
			return rest
		}
		for j < n && g.nameChar(g.ch(t, j)) {
			j += len(g.ch(t, j))
		}
		if at(t, j) == '[' {
			d := 0
			for j < n {
				switch t[j] {
				case '[':
					d++
				case ']':
					d--
				case '\'', '"', '\\', '`', '\n':
					return rest
				}
				j++
				if d <= 0 {
					break
				}
			}
			if d != 0 {
				return rest
			}
		}
		if at(t, j) == '+' {
			j++
		}
		if at(t, j) != '=' {
			return rest
		}
		j++
		stack := ""
		tick, wasDollar := false, false
		var s scanner
	value:
		for j < n {
			c := g.ch(t, j)
			s.step(c)
			if s.active {
				switch c {
				case " ", "\t":
					if stack == "" && !tick {
						break value
					}
				case "(":
					stack = ")" + stack
				case "{":
					if wasDollar {
						stack = "}" + stack
					}
				case ")", "}":
					if strings.HasPrefix(stack, c) {
						stack = stack[1:]
					}
				case "`":
					tick = !tick
				}
				wasDollar = c == "$" && !wasDollar
			} else {
				wasDollar = false
			}
			j += len(c)
		}
		if s.quote != 0 || stack != "" || tick {
			return rest
		}
		i = j
	}
}
