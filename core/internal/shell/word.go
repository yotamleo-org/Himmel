package shell

import (
	"strconv"
	"strings"
	"unicode/utf8"

	"mvdan.cc/sh/v3/syntax"
)

type Word struct {
	Raw          string        `json:"raw"`
	Type         string        `json:"t"`
	Subs         [][]Statement `json:"subs"`
	Values       []Value       `json:"vals,omitempty"`
	Prefix       *string       `json:"pfx,omitempty"`
	DynamicFirst *bool         `json:"dynfirst,omitempty"`
	DynamicKind  string        `json:"dk,omitempty"`
	Why          string        `json:"why,omitempty"`
	Ambiguity    string        `json:"ak,omitempty"`
}

type Value struct {
	Text       string  `json:"v"`
	Glob       bool    `json:"g"`
	GlobPrefix *string `json:"gp"`
}

const (
	marker   = '\x01'
	homeWhy  = "HOME is reassigned in this command"
	tildeWhy = "a ~ prefix this model does not expand"
)

func protect(s string) string {
	var b strings.Builder
	for _, c := range s {
		if strings.ContainsRune("[]{}*?,~\x01", c) {
			b.WriteByte(marker)
		}
		b.WriteRune(c)
	}
	return b.String()
}

func literal(s string, dq bool) string {
	s = strings.ReplaceAll(s, "\\\n", "")
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] == '\\' && i+1 < len(s) {
			if !dq {
				b.WriteByte(marker)
				i++
			} else if strings.ContainsRune("$`\"\\", rune(s[i+1])) {
				i++
			}
		}
		b.WriteByte(s[i])
	}
	if dq {
		return protect(b.String())
	}
	return b.String()
}

// Decode quote markers while locating the directory before the first live glob.
func value(s string) Value {
	var b strings.Builder
	var prefix *string
	for i := 0; i < len(s); i++ {
		if s[i] == marker && i+1 < len(s) {
			i++
		} else if prefix == nil && strings.ContainsRune("*?[", rune(s[i])) {
			p := b.String()
			if j := strings.LastIndexByte(p, '/'); j >= 0 {
				prefix = new(p[:j+1])
			} else {
				prefix = new("./")
			}
		}
		b.WriteByte(s[i])
	}
	return Value{b.String(), prefix != nil, prefix}
}

func ansi(s string) (string, string) {
	var b strings.Builder
	for len(s) > 0 {
		if s[0] != '\\' {
			b.WriteByte(s[0])
			s = s[1:]
			continue
		}
		s = s[1:]
		if len(s) == 0 {
			return "", "a trailing backslash"
		}
		if i := strings.IndexByte("abeEfnrtv\\'\"?", s[0]); i >= 0 {
			b.WriteByte("\a\b\x1b\x1b\f\n\r\t\v\\'\"?"[i])
			s = s[1:]
			continue
		}
		digits, base, limit := s, 8, 3
		if s[0] == 'x' {
			digits, base, limit = s[1:], 16, 2
		}
		n := 0
		for n < min(len(digits), limit) {
			if _, err := strconv.ParseUint(digits[n:n+1], base, 8); err != nil {
				break
			}
			n++
		}
		if n == 0 {
			r, _ := utf8.DecodeRuneInString(s)
			return "", "the escape \\" + string(r)
		}
		v, _ := strconv.ParseUint(digits[:n], base, 16)
		b.WriteRune(rune(v))
		s = digits[n:]
	}
	for _, c := range b.String() {
		if c > 126 || c < 32 && c != '\t' && c != '\n' {
			return "", "a decoded control or non-ASCII byte"
		}
	}
	return protect(b.String()), ""
}

type segment struct{ text, kind, why string }

func isPwd(s *syntax.CmdSubst) bool {
	if len(s.Stmts) != 1 || len(s.Stmts[0].Redirs) != 0 {
		return false
	}
	c, ok := s.Stmts[0].Cmd.(*syntax.CallExpr)
	return ok && len(c.Assigns) == 0 && len(c.Args) == 1 && len(c.Args[0].Parts) == 1 && c.Args[0].Lit() == "pwd"
}

func (m model) parts(raw *strings.Builder, parts []syntax.WordPart, dq bool) []segment {
	var segs []segment
	for _, part := range parts {
		var s segment
		switch p := part.(type) {
		case *syntax.Lit:
			raw.WriteString(p.Value)
			s.text = literal(p.Value, dq)
		case *syntax.SglQuoted:
			if p.Dollar {
				raw.WriteByte('$')
				s.text, s.why = ansi(p.Value)
				if s.why != "" {
					s.why = "$'…' with " + s.why
				}
			} else {
				s.text = protect(p.Value)
			}
			raw.WriteString("'" + p.Value + "'")
		case *syntax.DblQuoted:
			raw.WriteByte('"')
			inner := m.parts(raw, p.Parts, true)
			raw.WriteByte('"')
			if len(inner) > 0 {
				segs = append(segs, inner...)
				continue
			}
		case *syntax.ParamExp:
			name := p.Param.Value
			if p.Short {
				raw.WriteString("$" + name)
			} else {
				raw.WriteString("${" + name + "…}")
			}
			s.kind = "param"
			if !p.Excl && !p.Length && p.Index == nil && p.Slice == nil && p.Repl == nil && p.Names == 0 && p.Exp == nil {
				switch name {
				case "HOME":
					s.kind = ""
					s.text = protect(m.Home)
					if m.HomeTaint {
						s.why = homeWhy
					}
				case "PWD":
					s.kind = "pwd"
					if m.pwdTaint {
						s.why = "PWD is reassigned in this command"
					}
				}
			}
		case *syntax.CmdSubst:
			raw.WriteString("$(…)")
			s.kind = "subst"
			if isPwd(p) {
				s.kind = "pwd"
			}
		case *syntax.ProcSubst:
			raw.WriteString(p.Op.String() + "…)")
			s.kind = "psub"
		case *syntax.ArithmExp:
			raw.WriteString("$((…))")
			s.kind = "arith"
		case *syntax.ExtGlob:
			raw.WriteString(p.Op.String() + p.Pattern.Value + ")")
			s.text = protect(p.Op.String()) + "*" + protect(p.Pattern.Value) + "\x01)"
		}
		segs = append(segs, s)
	}
	return segs
}

func (m model) tilde(s string) (string, string) {
	loc := tildePrefix.FindStringIndex(s)
	if loc == nil {
		return s, ""
	}
	end := loc[1]
	if end < len(s) && s[end] != '/' {
		return "", tildeWhy
	}
	if m.HomeTaint {
		return "", homeWhy
	}
	return s[:end-1] + protect(m.Home) + s[end:], ""
}

func (w *Word) ambiguous(why string) *Word {
	w.Type, w.Why, w.Ambiguity = "amb", why, "ast-unresolved"
	if why == homeWhy {
		w.Ambiguity = "home-reassigned"
	}
	w.Values = nil
	return w
}

func (m model) word(node *syntax.Word) *Word {
	if node == nil {
		return nil
	}
	w := m.bare(node)
	for n := range syntax.Preorder(node) {
		switch p := n.(type) {
		case *syntax.CmdSubst:
			w.Subs = append(w.Subs, m.statements(p.Stmts))
		case *syntax.ProcSubst:
			w.Subs = append(w.Subs, m.statements(p.Stmts))
		}
	}
	return w
}

// bare is word without the statements of its substitutions.
func (m model) bare(node *syntax.Word) *Word {
	w := &Word{Subs: [][]Statement{}}
	var raw, enc strings.Builder
	segs := m.parts(&raw, node.Parts, false)
	w.Raw = raw.String()
	for _, s := range segs {
		if s.why != "" {
			return w.ambiguous(s.why)
		}
	}
	if len(segs) > 0 && segs[0].kind == "pwd" && (len(segs) == 1 || strings.HasPrefix(segs[1].text, "/")) {
		segs[0] = segment{text: "."}
	}
	for i, s := range segs {
		if s.kind != "" {
			p, why := m.tilde(enc.String())
			if why != "" {
				return w.ambiguous(tildeWhy)
			}
			v := value(p)
			w.Prefix = v.GlobPrefix
			if w.Prefix == nil {
				w.Prefix = &v.Text
			}
			w.Type, w.DynamicKind, w.DynamicFirst = "dyn", s.kind, new(i == 0)
			return w
		}
		enc.WriteString(s.text)
	}
	alts, ok := braces(enc.String())
	if !ok {
		return w.ambiguous("a brace expansion past 64 words")
	}
	w.Type = "lit"
	for _, a := range alts {
		p, why := m.tilde(a)
		if why != "" {
			return w.ambiguous(why)
		}
		w.Values = append(w.Values, value(p))
	}
	return w
}
