package shell

import (
	"strconv"
	"strings"
)

const MaxTokenBytes = 8192

type Token struct {
	Text       string
	Quoted     bool
	Expands    bool
	Globs      bool
	Assignment bool
	Segment    int
	Redirect   string
}

type Tokens struct {
	Words      []Token
	Separators []string
	Heredoc    bool
	ANSIC      bool
}

type heredoc struct {
	delim string
	tabs  bool
}

type tokenizer struct {
	Tokens
	s       string
	i       int
	ctx     []byte
	w       []byte
	win     bool
	wx      bool
	wg      bool
	wq      bool
	quoteAt int
	rop     string
	bad     bool
	pending []heredoc
}

// Tokenize splits a command. When it reports false, the tokens are those read
// before the part it could not read.
func Tokenize(s string) (Tokens, bool) {
	if len(s) > MaxTokenBytes {
		return Tokens{}, false
	}
	t := &tokenizer{s: s, quoteAt: -1}
	for t.i < len(s) {
		ok := false
		if t.top() == 'D' {
			ok = t.doubleQuoted()
		} else {
			ok = t.plain()
		}
		if !ok {
			return t.Tokens, false
		}
	}
	if len(t.ctx) > 0 {
		return t.Tokens, false
	}
	t.word()
	if t.rop != "" || t.bad {
		return t.Tokens, false
	}
	t.Separators = append(t.Separators, "")
	return t.Tokens, true
}

func (t *tokenizer) at(i int) byte {
	if i < len(t.s) {
		return t.s[i]
	}
	return 0
}

func (t *tokenizer) top() byte {
	if len(t.ctx) == 0 {
		return 0
	}
	return t.ctx[len(t.ctx)-1]
}

func (t *tokenizer) pop() { t.ctx = t.ctx[:len(t.ctx)-1] }

func (t *tokenizer) quote() {
	if t.quoteAt < 0 {
		t.quoteAt = len(t.w)
	}
	t.wq, t.win = true, true
}

func (t *tokenizer) quoted(text string, n int) {
	t.quote()
	t.w = append(t.w, text...)
	t.i += n
}

func (t *tokenizer) bare(text string, n int) {
	t.win = true
	t.w = append(t.w, text...)
	t.i += n
}

func (t *tokenizer) split(op string, n int) {
	t.segment(op)
	t.i += n
}

func (t *tokenizer) open(op string, kind byte, n int) {
	t.segment(op)
	t.ctx = append(t.ctx, kind)
	t.i += n
}

func (t *tokenizer) doubleQuoted() bool {
	c := t.s[t.i]
	next := t.at(t.i + 1)
	switch c {
	case '"':
		t.pop()
		t.i++
	case '\\':
		switch {
		case t.i+1 < len(t.s) && strings.IndexByte("$`\"\\", next) >= 0:
			t.quoted(string(next), 2)
		case next == '\n':
			t.i += 2
		default:
			t.quoted(`\`, 1)
		}
	case '$':
		if next == '(' {
			t.open("$(", 'P', 2)
			return true
		}
		t.wx = true
		t.quoted("$", 1)
	case '`':
		if strings.IndexByte(string(t.ctx), 'B') >= 0 {
			return false
		}
		t.open("`", 'B', 1)
	default:
		t.quoted(string([]byte{c}), 1)
	}
	return true
}

func (t *tokenizer) plain() bool {
	c := t.s[t.i]
	next := t.at(t.i + 1)
	switch c {
	case ' ', '\t':
		t.word()
		t.i++
	case '\n':
		t.split("nl", 1)
		t.bodies()
	case '\'':
		body, _, ok := strings.Cut(t.s[t.i+1:], "'")
		if !ok {
			return false
		}
		t.quoted(body, len(body)+2)
	case '"':
		t.quote()
		t.ctx = append(t.ctx, 'D')
		t.i++
	case '\\':
		switch {
		case next == '\n':
			t.i += 2
		case t.i+1 == len(t.s):
			t.quoted(`\`, 1)
		default:
			t.quoted(string([]byte{next}), 2)
		}
	case '$':
		return t.dollar()
	case '`':
		if t.top() == 'B' {
			t.segment("`")
			t.pop()
			t.resume()
		} else {
			t.segment("`")
			t.ctx = append(t.ctx, 'B')
		}
		t.i++
	case '#':
		if t.win {
			t.bare("#", 1)
		} else {
			body, _, _ := strings.Cut(t.s[t.i:], "\n")
			t.i += len(body)
		}
	case ';':
		if next == ';' {
			return false
		}
		t.split(";", 1)
	case '&':
		switch next {
		case '&':
			t.split("&&", 2)
		case '>':
			t.word()
			if t.rop != "" {
				return false
			}
			t.rop = "&>"
			if t.at(t.i+2) == '>' {
				t.rop = "&>>"
			}
			t.i += len(t.rop)
		default:
			t.split("&", 1)
		}
	case '|':
		if next == '|' || next == '&' {
			t.split("|"+string(next), 2)
		} else {
			t.split("|", 1)
		}
	case '(':
		t.open("(", 'S', 1)
	case ')':
		if top := t.top(); top != 'P' && top != 'S' {
			return false
		}
		t.segment(")")
		t.pop()
		t.resume()
		t.i++
	case '<', '>':
		return t.redirect()
	default:
		if strings.IndexByte("*?[{", c) >= 0 {
			t.wg = true
		}
		t.bare(string([]byte{c}), 1)
	}
	return true
}

func (t *tokenizer) dollar() bool {
	switch t.at(t.i + 1) {
	case '\'':
		t.ANSIC = true
		j := t.i + 2
		for j < len(t.s) && t.s[j] != '\'' {
			if t.s[j] == '\\' {
				j++
			}
			j++
		}
		if j >= len(t.s) {
			return false
		}
		body, ok := DecodeANSIC(t.s[t.i+2 : j])
		if !ok {
			return false
		}
		t.quoted(body, j+1-t.i)
	case '"':
		t.quote()
		t.ctx = append(t.ctx, 'D')
		t.i += 2
	case '(':
		t.open("$(", 'P', 2)
	case '{':
		body, _, ok := strings.Cut(t.s[t.i+2:], "}")
		if !ok || body == "" || strings.ContainsFunc(body, notParameter) {
			return false
		}
		t.wx = true
		t.bare("${"+body+"}", len(body)+3)
	default:
		t.wx = true
		t.bare("$", 1)
	}
	return true
}

func notParameter(r rune) bool {
	return !isNameByte(r) && !strings.ContainsRune("#!@*?$-", r)
}

func isNameByte(r rune) bool {
	return r == '_' || (r >= '0' && r <= '9') || (r|0x20 >= 'a' && r|0x20 <= 'z')
}

func (t *tokenizer) redirect() bool {
	fd := ""
	if t.win && !t.wq && t.rop == "" && strings.Trim(string(t.w), "0123456789") == "" {
		fd = string(t.w)
		t.w, t.win, t.quoteAt = nil, false, -1
	}
	t.word()
	if t.rop != "" {
		return false
	}
	rest := t.s[t.i:]
	op := rest[:1]
	for _, candidate := range []string{"<<<", "<<-", "<<", "<&", "<>", "<(", ">>", ">&", ">|", ">("} {
		if strings.HasPrefix(rest, candidate) {
			op = candidate
			break
		}
	}
	if op == "<(" || op == ">(" {
		if fd != "" {
			return false
		}
		t.open(op, 'P', 2)
		return true
	}
	if op == "<<" || op == "<<-" {
		t.Heredoc = true
	}
	t.rop = fd + op
	t.i += len(op)
	return true
}

func (t *tokenizer) word() {
	if t.win {
		text := string(t.w)
		tok := Token{
			Text: text, Quoted: t.wq, Expands: t.wx, Globs: t.wg,
			Segment: len(t.Separators), Redirect: t.rop,
		}
		if t.rop == "" {
			if n := assignmentName(text); n > 0 {
				tok.Assignment = t.quoteAt < 0 || t.quoteAt > n
			}
		}
		if HeredocOperator(t.rop) {
			t.pending = append(t.pending, heredoc{text, strings.HasSuffix(t.rop, "-")})
		}
		t.Words = append(t.Words, tok)
		t.rop = ""
	}
	t.w, t.win, t.wq, t.wx, t.wg, t.quoteAt = nil, false, false, false, false, -1
}

func HeredocOperator(op string) bool {
	if op != "" && op[0] >= '0' && op[0] <= '9' {
		op = op[1:]
	}
	return op == "<<" || op == "<<-"
}

func assignmentName(s string) int {
	name, _, ok := strings.Cut(s, "=")
	if !ok || name == "" || (name[0] >= '0' && name[0] <= '9') {
		return 0
	}
	if strings.ContainsFunc(name, func(r rune) bool { return !isNameByte(r) }) {
		return 0
	}
	return len(name)
}

func (t *tokenizer) segment(op string) {
	t.word()
	if t.rop != "" {
		t.bad = true
	}
	t.Separators = append(t.Separators, op)
}

func (t *tokenizer) resume() {
	if t.top() == 'D' {
		t.win, t.wq = true, true
		if t.quoteAt < 0 {
			t.quoteAt = 0
		}
	}
}

func (t *tokenizer) bodies() {
	for _, h := range t.pending {
		for t.i < len(t.s) {
			line, _, _ := strings.Cut(t.s[t.i:], "\n")
			t.i += len(line) + 1
			if h.tabs {
				line = strings.TrimLeft(line, "\t")
			}
			if line == h.delim {
				break
			}
		}
	}
	t.pending = nil
}

func DecodeANSIC(b string) (string, bool) {
	if strings.Contains(b, `\c\`) {
		for r := b; r != ""; {
			switch {
			case strings.HasPrefix(r, `\c\`):
				return "", false
			case r[0] == '\\' && len(r) > 1:
				r = r[2:]
			default:
				r = r[1:]
			}
		}
	}
	var out []byte
	simple := map[byte]byte{
		'a': 7, 'b': 8, 'e': 27, 'E': 27, 'f': 12, 'n': 10, 'r': 13, 't': 9, 'v': 11,
		'\\': '\\', '\'': '\'', '"': '"', '?': '?',
	}
	for i := 0; i < len(b); {
		if b[i] != '\\' {
			out = append(out, b[i])
			i++
			continue
		}
		if i+1 == len(b) {
			out = append(out, '\\')
			i++
			continue
		}
		c := b[i+1]
		k := i + 2
		switch {
		case simple[c] != 0:
			out = append(out, simple[c])
		case c >= '0' && c <= '7':
			k = i + 1
			n := digits(b[k:], 3, 8)
			v, _ := strconv.ParseUint(b[k:k+n], 8, 64)
			k += n
			if v&255 == 0 {
				return string(out), true
			}
			out = append(out, byte(v))
		case c == 'x' || c == 'u' || c == 'U':
			n := digits(b[k:], map[byte]int{'x': 2, 'u': 4, 'U': 8}[c], 16)
			if n == 0 {
				out = append(out, '\\', c)
				break
			}
			v, _ := strconv.ParseUint(b[k:k+n], 16, 64)
			switch {
			case c != 'x' && v >= 128:
				out = append(out, '\\', c)
				out = append(out, b[k:k+n]...)
			case v == 0:
				return string(out), true
			default:
				out = append(out, byte(v))
			}
			k += n
		case c == 'c':
			if k == len(b) {
				out = append(out, `\c`...)
				break
			}
			v := b[k] & 31
			if b[k] == '?' {
				v = 127
			}
			k++
			if v == 0 {
				return string(out), true
			}
			out = append(out, v)
		default:
			out = append(out, '\\', c)
		}
		i = k
	}
	return string(out), true
}

func digits(s string, limit, base int) int {
	n := 0
	for n < limit && n < len(s) {
		if _, err := strconv.ParseUint(s[n:n+1], base, 8); err != nil {
			break
		}
		n++
	}
	return n
}
