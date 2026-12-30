package maincheckout

import (
	"regexp"
	"strconv"
	"strings"
)

func (g *guard) decodeANSI(s string) string {
	var o strings.Builder
	digits := func(k, limit int, ok func(string) bool) int {
		n := 0
		for n < limit && ok(g.ch(s, k+n)) {
			n++
		}
		return n
	}
	for k := 0; k < len(s); {
		if s[k] != '\\' {
			plain := before(s[k:], `\`)
			o.WriteString(plain)
			k += len(plain)
			continue
		}
		k++
		c := g.ch(s, k)
		k += max(1, len(c))
		var v uint64
		switch {
		case c == "a":
			v = 7
		case c == "b":
			v = 8
		case c == "e" || c == "E":
			v = 27
		case c == "f":
			v = 12
		case c == "n":
			v = 10
		case c == "r":
			v = 13
		case c == "t":
			v = 9
		case c == "v":
			v = 11
		case c == "x" || c == "u" || c == "U":
			n := digits(k, map[string]int{"x": 2, "u": 4, "U": 8}[c], hexDigit)
			if n == 0 {
				o.WriteString(c)
				continue
			}
			v, _ = strconv.ParseUint(s[k:k+n], 16, 64)
			k += n
		case octal(c):
			n := digits(k, 2, octal)
			v, _ = strconv.ParseUint(c+s[k:k+n], 8, 64)
			k += n
		case c == "c":
			k += max(1, len(g.ch(s, k)))
			o.WriteByte('?')
			continue
		default:
			o.WriteString(c)
			continue
		}
		switch {
		case v == 0 || v >= 128:
			o.WriteByte('?')
		case v != '\n':
			o.WriteByte(byte(v))
		}
	}
	return chomp(o.String())
}

var protectANSI = strings.NewReplacer(quoted, quoted+quoted, "$", quoted+"d", "`", quoted+"b", `"`, quoted+"q",
	"'", quoted+"a", `\`, quoted+"e", "*", quoted+"s", "?", quoted+"m", "[", quoted+"l")

func (g *guard) decodeSpans(t string) string {
	var o strings.Builder
	var state byte
	put := func(c string) {
		if c == quoted {
			o.WriteString(quoted)
		}
		o.WriteString(c)
	}
	for k := 0; k < len(t); {
		c := g.ch(t, k)
		next := at(t, k+1)
		switch {
		case state == '\'':
			if c == "'" {
				state = 0
			}
			put(c)
			k += len(c)
		case c == `\`:
			n := g.ch(t, k+1)
			o.WriteString(c)
			put(n)
			k += 1 + max(1, len(n))
		case c == `"`:
			if state == '"' {
				state = 0
			} else {
				state = '"'
			}
			o.WriteString(c)
			k++
		case state == 0 && c == "'":
			state = '\''
			o.WriteString(c)
			k++
		case state == 0 && c == "$" && next == '$':
			o.WriteString("$$")
			k += 2
		case state == 0 && c == "$" && next == '\'':
			body, end := ansiBody(t, k+2)
			k = end
			o.WriteString(protectANSI.Replace(g.decodeANSI(body)))
		default:
			put(c)
			k += len(c)
		}
	}
	return chomp(o.String())
}

func ansiBody(t string, k int) (body string, end int) {
	start := k
	for k < len(t) && t[k] != '\'' {
		if t[k] == '\\' {
			k++
		}
		k++
	}
	return t[start:min(k, len(t))], k + 1
}

func (g *guard) unquote(t string) string {
	if !anyOf(t, "'\"\\$`"+lineMark) {
		return t
	}
	t = strings.ReplaceAll(t, lineMark, "\n")
	if strings.Contains(t, "$'") || strings.Contains(t, `$"`) {
		var o strings.Builder
		for k := 0; k < len(t); {
			switch {
			case t[k] == '$' && at(t, k+1) == '\'':
				body, end := ansiBody(t, k+2)
				k = end
				o.WriteString(g.decodeANSI(body))
			case t[k] == '$' && at(t, k+1) == '"':
				k++
			default:
				o.WriteByte(t[k])
				k++
			}
		}
		t = o.String()
	}
	t = drop(t, "\"'`")
	if !strings.Contains(t, `\`) {
		return t
	}
	t = strings.ReplaceAll(t, "\\\n", "")
	var o strings.Builder
	for i := 0; i < len(t); i++ {
		if t[i] == '\\' {
			i++
			if i == len(t) {
				break
			}
		}
		o.WriteByte(t[i])
	}
	return o.String()
}

func (g *guard) unquoted(t string) string { return chomp(g.unquote(t)) }

var (
	headQuotes  = regexp.MustCompile(`^["']+`)
	tailQuotes  = regexp.MustCompile(`["']+$`)
	slashQuotes = regexp.MustCompile(`/["']+`)
	quotesSlash = regexp.MustCompile(`["']+/`)
)

func (g *guard) expandRaw(word string) (string, bool) {
	t := strings.ReplaceAll(word, lineMark, "\n")
	if strings.Contains(t, "$'") {
		t = g.decodeSpans(t)
	} else {
		t = strings.ReplaceAll(t, quoted, quoted+quoted)
	}
	if anyOf(t, `"'`) {
		parts := strings.Split(t, "\n")
		for i, p := range parts {
			p = tailQuotes.ReplaceAllString(headQuotes.ReplaceAllString(p, ""), "")
			parts[i] = quotesSlash.ReplaceAllString(slashQuotes.ReplaceAllString(p, "/"), "/")
		}
		t = chomp(strings.Join(parts, "\n"))
	}
	t = g.trimRight(g.trimLeft(t))
	if t == "" {
		return "", false
	}
	for _, name := range []string{"~", "$HOME", "${HOME}"} {
		if t == name || strings.HasPrefix(t, name+"/") {
			if g.homeTaint {
				return "", false
			}
			t = g.home + t[len(name):]
			break
		}
	}
	return t, t != ""
}

func (g *guard) expand(word string) (string, bool) {
	t, ok := g.expandRaw(word)
	if !ok || anyOf(t, "$`*?[") {
		return "", false
	}
	return g.unmark(t), true
}

func (g *guard) unmark(t string) string {
	if !strings.Contains(t, quoted) {
		return t
	}
	var o strings.Builder
	for k := 0; k < len(t); k++ {
		if t[k] != quoted[0] {
			o.WriteByte(t[k])
			continue
		}
		k++
		if k == len(t) {
			o.WriteString(quoted)
			break
		}
		if i := strings.IndexByte("dbqaesml"+quoted, t[k]); i >= 0 {
			o.WriteByte(("$`\"'\\*?[" + quoted)[i])
		} else {
			o.WriteString(quoted)
			o.WriteByte(t[k])
		}
	}
	return o.String()
}

func (g *guard) globPrefix(word string) (string, bool) {
	t, ok := g.expandRaw(word)
	t = chomp(t)
	if !ok || dynamic(t) || !anyOf(t, "*?[") {
		return "", false
	}
	return chomp(g.unmark(dirPrefix(t[:strings.IndexAny(t, "*?[")]))), true
}

func dirPrefix(s string) string {
	if i := strings.LastIndexByte(s, '/'); i >= 0 {
		return s[:i+1]
	}
	return "./"
}

func (g *guard) resolve(word, cwd string) (string, bool) {
	t, ok := g.expand(word)
	if !ok {
		return "", false
	}
	if g.absolute(t) {
		return t, true
	}
	return strings.TrimSuffix(cwd, "/") + "/" + t, true
}

func (g *guard) resolved(word, cwd string) (string, bool) {
	r, ok := g.resolve(word, cwd)
	return chomp(r), ok
}

func longName(tok string) string { return before(strings.TrimPrefix(tok, "--"), "=") }

func longValue(tok string) string {
	_, v, _ := strings.Cut(strings.TrimPrefix(tok, "--"), "=")
	return v
}

func abbreviates(full, tok string) bool {
	n := longName(tok)
	return n != "" && strings.HasPrefix(full, n)
}

type copyOptions struct {
	dir                                    string
	wantDir, noDir, noDeref, remove, force bool
}

func scanCopyOption(tok string) (o copyOptions) {
	if strings.HasPrefix(tok, "--") {
		switch {
		case abbreviates("no-target-directory", tok):
			o.noDir = true
		case abbreviates("no-dereference", tok):
			o.noDeref = true
		case abbreviates("remove-destination", tok):
			o.remove = true
		case abbreviates("force", tok):
			o.force = true
		case abbreviates("target-directory", tok):
			o.dir = longValue(tok)
			o.wantDir = o.dir == ""
		}
		return o
	}
	if len(tok) < 2 || tok[0] != '-' {
		return o
	}
	for i := 1; i < len(tok); i++ {
		switch tok[i] {
		case 'T':
			o.noDir = true
		case 'n':
			o.noDeref = true
		case 'f':
			o.force = true
		case 't':
			o.dir = tok[i+1:]
			o.wantDir = o.dir == ""
			return o
		}
	}
	return o
}

const (
	follow = "follow"
	entry  = "entry"
	both   = "both"
)

func operandMode(raw, mode string) string {
	if mode == entry {
		t := strings.TrimSuffix(strings.TrimSuffix(raw, `"`), "'")
		if t == "." || t == ".." || strings.HasSuffix(t, "/") || strings.HasSuffix(t, "/.") || strings.HasSuffix(t, "/..") {
			return follow
		}
	}
	return mode
}

// ambiguous refuses $'…' spans that the shells decode differently.
func (g *guard) ambiguous(t string) {
	if !strings.Contains(t, "$'") {
		return
	}
	run := 0
	var s scanner
	for k := 0; k < len(t); {
		c := g.ch(t, k)
		if c == "'" && run > 0 && s.quote == 0 && !s.esc {
			body, end := ansiBody(t, k+1)
			if run%2 == 0 {
				if strings.Contains(body, `\`) {
					g.deny("shell-ambiguous", "$$'"+body+"'", "($$' is a plain quote to bash, ANSI-C to zsh)", "")
				}
			} else {
				g.ambiguousSpan(body, g.ch(t, end))
			}
		}
		s.step(c)
		if c == "$" && s.active {
			run++
		} else {
			run = 0
		}
		k += len(c)
	}
}

func (g *guard) ambiguousSpan(s, next string) {
	take := func(k, limit int, ok func(string) bool) string {
		n := 0
		for n < limit && ok(g.ch(s, k+n)) {
			n++
		}
		return between(s, k, n)
	}
	for k := 0; k < len(s); {
		if s[k] != '\\' {
			k++
			continue
		}
		d := g.ch(s, k+1)
		k += 1 + max(1, len(d))
		nul := false
		switch {
		case d == "x":
			if at(s, k) == '{' {
				if hexDigit(g.ch(s, k+1)) {
					g.deny("shell-ambiguous", "$'"+s+"'", `(\x{…} decodes three ways)`, "")
				}
				nul = true
				break
			}
			h := take(k, 2, hexDigit)
			k += len(h)
			nul = strings.Trim(h, "0") == ""
		case d == "u" || d == "U":
			h := take(k, map[string]int{"u": 4, "U": 8}[d], hexDigit)
			k += len(h)
			nul = strings.Trim(h, "0") == ""
		case octal(d):
			h := d + take(k, 2, octal)
			k += len(h) - 1
			v, _ := strconv.ParseUint(h, 8, 16)
			nul = v&255 == 0
		case d == "c":
			c := g.ch(s, k)
			nul = oneOf(c, "@", "`", " ")
			k += max(1, len(c))
		}
		if !nul {
			continue
		}
		if k < len(s) {
			g.deny("shell-ambiguous", "$'"+s+"'", "(a NUL escape inside the span ends the name early)", "")
		}
		if !oneOf(next, "", " ", "\t", "\n", ";", "&", "|", "(", ")", "<", ">") {
			g.deny("shell-ambiguous", "$'"+s+"'"+next, "(a NUL escape ends the name before the word does)", "")
		}
	}
}
