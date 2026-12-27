package maincheckout

import "strings"

const (
	stub     = "\x01"
	pipeMark = "\x02"
	subOpen  = "\x03+"
	subClose = "\x03-"
	pwdStub  = "\x05"
	lineMark = "\x06"
	quoted   = "\x0e"
)

type scanner struct {
	quote  byte
	esc    bool
	active bool
	dollar bool
}

func (s *scanner) step(c string) {
	dl := s.dollar
	s.dollar = false
	if s.esc {
		s.esc, s.active = false, false
		return
	}
	if s.quote != 0 {
		switch {
		case s.quote != '\'' && c == `\`:
			s.esc = true
		case s.quote == 'A':
			if c == "'" {
				s.quote = 0
			}
		case c == string(s.quote):
			s.quote = 0
		}
		s.active = false
		return
	}
	switch c {
	case `\`:
		s.esc, s.active = true, false
	case "'":
		s.quote = '\''
		if dl {
			s.quote = 'A'
		}
		s.active = false
	case `"`:
		s.quote, s.active = '"', false
	case "$":
		s.active = true
		s.dollar = !dl
	default:
		s.active = true
	}
}

func (s *scanner) live() bool { return !s.esc && s.quote != '\'' && s.quote != 'A' }

func (g *guard) blankHeredocs(text string, nest bool) (result string, rare bool) {
	if !strings.Contains(strings.ReplaceAll(text, "\\\n", ""), "<<") {
		return chomp(text), false
	}
	var out, ncode strings.Builder
	nl, nopen := 0, 0
	unsure, allq, allgit := false, true, true
	pd := []int{0}
	active, dash, pendDash := false, false, false
	term, pend := "", ""
	var s scanner
	for _, line := range strings.Split(text, "\n") {
		if active {
			check := line
			if dash {
				check = strings.TrimLeft(check, "\t")
			}
			if check == term {
				active = false
				out.WriteString(line)
			}
			out.WriteByte('\n')
			continue
		}
		prev := ""
	scan:
		for i := 0; i < len(line); {
			c := g.ch(line, i)
			if nest && s.quote == '"' && !s.esc && c == "$" && at(line, i+1) == '(' && at(line, i+2) != '(' {
				nl++
				pd = append(pd[:nl], 1)
				s.quote, s.dollar = 0, false
				prev = "("
				i += 2
				continue
			}
			s.step(c)
			if nl > 0 {
				ncode.WriteString(c)
			}
			if nl > 0 && s.active {
				switch c {
				case "#", "`":
					unsure = true
				case "(":
					pd[nl]++
				case ")":
					pd[nl]--
					if pd[nl] == 0 {
						nl--
						s.quote = '"'
						prev = c
						i++
						continue
					}
				}
			}
			if s.active {
				switch c {
				case "#":
					if oneOf(prev, "", " ", "\t", ";", "&", "|", "(", ")") {
						break scan
					}
				case "<":
					if !active && pend == "" && prev != "<" && at(line, i+1) == '<' && at(line, i+2) != '<' {
						head := line[:i]
						if strings.Count(head, "((") > strings.Count(head, "))") {
							break
						}
						word, bare, dashed, ok := g.heredocWord(line[i+2:])
						if !ok {
							allgit = false
							break
						}
						term = word
						nopen++
						if bare {
							allq = false
						}
						dash = dashed
						active = true
						if !g.matches(gitMessagePat, head) {
							allgit = false
						}
					}
				}
			}
			prev = c
			i += len(c)
		}
		if active && s.esc {
			pend, pendDash = term, dash
			active = false
		} else if pend != "" && !s.esc {
			active = true
			term, dash = pend, pendDash
			pend = ""
		}
		if !active {
			s.step("\n")
		}
		if nl > 0 {
			ncode.WriteByte('\n')
		}
		out.WriteString(line)
		out.WriteByte('\n')
	}
	if nest {
		if strings.Contains(ncode.String(), "${") || g.matches(caseWordPat, ncode.String()) {
			unsure = true
		}
		if unsure || nl != 0 || active || pend != "" {
			return g.blankHeredocs(text, false)
		}
	}
	if active || pend != "" {
		if term == "" {
			term = pend
		}
		g.deny("unresolved-heredoc", "<<"+term+" (terminator not found)", "", "")
	}
	if nest && nopen > 0 && allq && allgit && s.quote == 0 {
		rare = strings.Count(strings.ReplaceAll(text, "\\\n", ""), "<<") == nopen
	}
	return chomp(out.String()), rare
}

func (g *guard) heredocWord(rest string) (word string, bare, dash, ok bool) {
	if strings.HasPrefix(rest, "-") {
		dash = true
		rest = rest[1:]
	}
	rest = g.trimLeft(rest)
	name := func(s string) string {
		n := 0
		for n < len(s) && (s[n] == '_' || s[n] >= 'a' && s[n] <= 'z' || s[n] >= 'A' && s[n] <= 'Z' || n > 0 && s[n] >= '0' && s[n] <= '9') {
			n++
		}
		return s[:n]
	}
	switch at(rest, 0) {
	case '"', '\'':
		word = name(rest[1:])
		ok = word != "" && at(rest, 1+len(word)) == rest[0]
	case '\\':
		word = name(rest[1:])
		ok = word != ""
	default:
		word = name(rest)
		bare = true
		ok = word != ""
	}
	return word, bare, dash, ok
}

func simple(text string) bool {
	for i := 0; i < len(text); i++ {
		switch c := text[i]; {
		case c == '\'' || c == '"' || c == '\\' || c == '\r' || c == '\v' || c == '\f' || c >= 0x80:
			return false
		}
	}
	return true
}

func (g *guard) untrusted(text string) bool {
	if simple(text) && !anyOf(text, "()&") {
		return g.matches(keywordPat, text)
	}
	var s scanner
	var w strings.Builder
	quotedWord := false
	prevact := ""
	for i := 0; i < len(text); {
		c := g.ch(text, i)
		i += len(c)
		s.step(c)
		if !s.active {
			quotedWord = true
			prevact = ""
			continue
		}
		switch c {
		case "(", ")":
			return true
		case "&":
			pair := prevact + g.ch(text, i)
			if !(strings.HasPrefix(pair, ">") || strings.HasPrefix(pair, "<") || strings.HasSuffix(pair, ">") ||
				strings.HasPrefix(pair, "&") || strings.HasSuffix(pair, "&")) {
				return true
			}
		}
		if g.isSpace(c) || oneOf(c, ";", "&", "|") {
			if !quotedWord && keywordSet.has(w.String()) {
				return true
			}
			w.Reset()
			quotedWord = false
		} else {
			w.WriteString(c)
		}
		prevact = c
	}
	return !quotedWord && keywordSet.has(w.String())
}

func (g *guard) isColon(v string) bool {
	return g.trimRight(g.trimLeft(strings.TrimPrefix(v, pipeMark))) == ":"
}

func unpipe(v string) (clause string, piped bool) {
	return strings.CutPrefix(v, pipeMark)
}

func arithEnd(t string, i int) (int, bool) {
	d := 2
	for j := i + 2; j < len(t); j++ {
		switch t[j] {
		case '(':
			if t[j-1] == '$' {
				return 0, false
			}
			d++
		case ')':
			d--
			if d == 1 {
				return j + 1, at(t, j+1) == ')'
			}
		case '\'', '"', '\\', '`', ';', '&', '|', 1, 5, '\n':
			return 0, false
		}
	}
	return 0, false
}

func (g *guard) splitClauses(text string, skel bool) []string {
	var out strings.Builder
	pipe := g.untrusted(text)
	emit := func(c string) {
		if pipe && g.hasNonSpace(c) {
			out.WriteString(pipeMark)
		}
		out.WriteString(c)
		out.WriteByte('\n')
	}
	if simple(text) && !anyOf(text, "|&()") {
		for {
			i := strings.IndexAny(text, ";\n")
			if i < 0 {
				emit(text)
				return lines(out.String())
			}
			emit(text[:i])
			text = text[i+1:]
		}
	}
	var s scanner
	var clause strings.Builder
	var pend []string
	hold := func() {
		pend = append(pend, clause.String())
		clause.Reset()
	}
	flush := func() {
		for _, p := range pend {
			emit(p)
		}
		pend = nil
	}
	prevact := ""
	for i := 0; i < len(text); {
		c := g.ch(text, i)
		s.step(c)
		next := at(text, i+len(c))
		switch {
		case s.active && c == "|":
			if prevact == ">" {
				clause.WriteString(c)
				break
			}
			hold()
			if prevact != "|" && next != '|' {
				pipe = true
			}
			flush()
			pipe = true
		case s.active && c == "&":
			hold()
			if prevact != ">" && prevact != "<" && next != '>' {
				flush()
			}
		case s.active && (c == ";" || c == "\n"):
			hold()
			flush()
		case s.active && c == "(":
			if skel && prevact == "$" && (next == stub[0] || next == pwdStub[0]) {
				clause.WriteString(c)
				break
			}
			if prevact == "$" && next == '(' {
				if end, ok := arithEnd(text, i); ok {
					clause.WriteString(text[i : end+1])
					i = end + 1
					prevact = ")"
					continue
				}
			}
			hold()
		case !s.active && c == "\n" && s.quote != 0 && g.encodeLines:
			clause.WriteString(lineMark)
		default:
			clause.WriteString(c)
		}
		prevact = ""
		if s.active {
			prevact = c
		}
		i += len(c)
	}
	hold()
	flush()
	return lines(out.String())
}

func (g *guard) tokenize(text string) []string {
	if simple(text) {
		return strings.FieldsFunc(text, func(r rune) bool { return r == ' ' || r == '\t' || r == '\n' })
	}
	var out, tok strings.Builder
	have := false
	end := func() {
		if have {
			out.WriteString(tok.String())
			out.WriteByte('\n')
			tok.Reset()
			have = false
		}
	}
	var s scanner
	for i := 0; i < len(text); {
		c := g.ch(text, i)
		i += len(c)
		s.step(c)
		if s.active && g.isSpace(c) {
			end()
			continue
		}
		tok.WriteString(c)
		have = true
	}
	end()
	return lines(out.String())
}

func (g *guard) spaceRedirects(text string) string {
	if !anyOf(text, "<>") {
		return chomp(text)
	}
	var out strings.Builder
	var s scanner
	prev, prevact := "", ""
	digits := true
	for i := 0; i < len(text); {
		c := g.ch(text, i)
		i += len(c)
		s.step(c)
		if s.active && (c == ">" || c == "<") && prevact != c && !(c == ">" && prevact == "<") &&
			prev != "" && !g.isSpace(prevact) && !digits {
			out.WriteByte(' ')
		}
		out.WriteString(c)
		switch {
		case !s.active:
			digits = false
		case g.isSpace(c):
			digits = true
		case !digit(c):
			digits = false
		}
		prev = c
		prevact = ""
		if s.active {
			prevact = c
		}
	}
	return chomp(out.String())
}

func joinLines(t string) string {
	var o strings.Builder
	for {
		head, rest, ok := strings.Cut(t, `\`)
		o.WriteString(head)
		if !ok {
			return o.String()
		}
		if rest == "" {
			o.WriteByte('\\')
			return o.String()
		}
		if rest[0] != '\n' {
			o.WriteByte('\\')
			o.WriteByte(rest[0])
		}
		t = rest[1:]
	}
}

func (g *guard) substEnd(text string, j int) int {
	depth, inCase, braces := 1, 0, 0
	w := ""
	var s scanner
scan:
	for j < len(text) {
		c := g.ch(text, j)
		if s.live() {
			if c == "$" && at(text, j+1) == '(' && at(text, j+2) != '(' {
				j = g.substEnd(text, j+2) + 1
				s.dollar = false
				w = ""
				continue
			}
			if c == "`" {
				j = backtickEnd(text, j+1) + 1
				w = ""
				s.dollar = false
				continue
			}
			if c == "$" && at(text, j+1) == '{' {
				braces++
			} else if c == "}" && braces > 0 {
				braces--
			}
		}
		s.step(c)
		if s.active {
			if g.nameChar(c) {
				w += c
				j += len(c)
				continue
			}
			switch {
			case w == "case":
				inCase++
			case w == "esac" && inCase > 0:
				inCase--
			}
			w = ""
			switch c {
			case "(":
				if braces == 0 {
					depth++
				}
			case ")":
				if inCase == 0 && braces == 0 {
					depth--
					if depth == 0 {
						break scan
					}
				}
			}
		}
		j += len(c)
	}
	return min(j, len(text))
}

func backtickEnd(text string, j int) int {
	for j < len(text) && text[j] != '`' {
		if text[j] == '\\' {
			j++
		}
		j++
	}
	return j
}

func (g *guard) splitSubsts(text string) (skel string, bodies []string) {
	text = strings.ReplaceAll(strings.ReplaceAll(text, stub, "_"), pwdStub, "_")
	var out strings.Builder
	var s scanner
	for i := 0; i < len(text); {
		c := g.ch(text, i)
		end := -1
		body := ""
		if s.live() {
			if c == "`" {
				end = min(backtickEnd(text, i+1), len(text))
				raw := text[i+1 : max(end, i+1)]
				var b strings.Builder
				for k := 0; k < len(raw); k++ {
					if raw[k] == '\\' {
						switch at(raw, k+1) {
						case '$', '`', '\\':
							k++
						case '"':
							if s.quote == '"' {
								k++
							}
						}
					}
					b.WriteByte(raw[k])
				}
				body = b.String()
			} else if c == "$" && at(text, i+1) == '(' && at(text, i+2) != '(' {
				end = g.substEnd(text, i+2)
				body = text[min(i+2, end):end]
			}
		}
		if end < 0 {
			out.WriteString(c)
			s.step(c)
			i += len(c)
			continue
		}
		mark := pwdStub
		if !oneOf(g.trimRight(g.trimLeft(body)), "pwd", "pwd -P", "pwd -L") {
			mark = stub
			bodies = append(bodies, body)
		}
		if c == "`" {
			out.WriteString("`" + mark + "`")
		} else {
			out.WriteString("$(" + mark + ")")
		}
		i = end + 1
		s.dollar = false
	}
	return out.String(), bodies
}

func (g *guard) verbClauses(text string) []string {
	text = strings.ReplaceAll(text, "\x03", "_")
	if !strings.Contains(text, "$(") && !strings.Contains(text, "`") {
		return g.splitClauses(text, false)
	}
	skel, bodies := g.splitSubsts(text)
	var out []string
	for _, line := range g.splitClauses(skel, true) {
		for n := strings.Count(line, stub); n > 0 && len(bodies) > 0; n-- {
			out = append(out, subOpen)
			out = append(out, g.verbClauses(bodies[0])...)
			out = append(out, subClose)
			bodies = bodies[1:]
		}
		out = append(out, line)
	}
	return out
}
