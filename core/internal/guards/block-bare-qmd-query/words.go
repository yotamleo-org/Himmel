package bareqmd

import "strings"

// empty marks, while words are being read, an empty quoted string.
const empty = 1

// boundary says that a word can start after b, and end before it when b is in
// the second set.
func boundary(b byte, more string) bool {
	return b == 0 || strings.IndexByte(" \t;&|<>`"+more, b) >= 0
}

type reader struct{ out []byte }

func (r *reader) quoted(b byte) {
	if word(b) && b != '_' || strings.IndexByte("./~@:,+=%^-", b) >= 0 {
		r.out = append(r.out, b)
		return
	}
	r.out = append(r.out, '_')
}

// unquoted is the first line that qmd_words prints: the command's words after
// quote removal. ok is false where the script's reader gives up.
func unquoted(s string) (words string, ok bool, err error) {
	n := len(s)
	if n > maxBytes {
		return "", false, nil
	}
	r := &reader{}
	var ctx []byte
	wordStart, emptyQuote := true, false
	at := func(i int) byte {
		if i < n {
			return s[i]
		}
		return 0
	}
	closeQuote := func() {
		ctx = ctx[:len(ctx)-1]
		if emptyQuote {
			r.out = append(r.out, empty)
			emptyQuote = false
		}
	}
	for i := 0; i < n; {
		c, c2 := s[i], at(i+1)
		var top byte
		if len(ctx) > 0 {
			top = ctx[len(ctx)-1]
		}
		if top == 'S' {
			if c == '\'' {
				closeQuote()
			} else {
				emptyQuote = false
				r.quoted(c)
			}
			i++
			continue
		}
		if top == 'D' {
			if c != '"' && (c != '\\' || c2 != '\n') {
				emptyQuote = false
			}
			switch c {
			case '"':
				wordStart = false
				i++
				closeQuote()
			case '\\':
				switch c2 {
				case '$', '`', '"', '\\':
					r.quoted(c2)
					i += 2
				case '\n':
					i += 2
				default:
					r.quoted('\\')
					i++
				}
			case '$':
				if c2 == '(' {
					r.out = append(r.out, "$("...)
					ctx = append(ctx, 'P')
					wordStart = true
					i += 2
				} else {
					r.out = append(r.out, '$')
					i++
				}
			case '`':
				r.out = append(r.out, '`')
				ctx = append(ctx, 'B')
				wordStart = true
				i++
			default:
				r.quoted(c)
				i++
			}
			continue
		}
		switch c {
		case '\'':
			ctx = append(ctx, 'S')
			wordStart, emptyQuote = false, true
			i++
		case '"':
			ctx = append(ctx, 'D')
			wordStart, emptyQuote = false, true
			i++
		case '\\':
			switch {
			case c2 == '\n':
			case i+1 >= n:
				r.quoted('\\')
			default:
				r.quoted(c2)
				wordStart = false
			}
			i += 2
		case '$':
			wordStart = false
			switch {
			case c2 == '"' || c2 == '\'':
				return "", false, noAnswer("$-quoted string")
			case c2 == '(' && at(i+2) == '(':
				k, d := i+3, 2
				for d > 0 {
					if k >= n {
						return "", false, nil
					}
					switch s[k] {
					case '(':
						d++
					case ')':
						d--
					case '\'', '"', '\\', '`':
						return "", false, nil
					case '$':
						if at(k+1) == '(' {
							return "", false, nil
						}
					}
					k++
				}
				if s[k-2] != ')' {
					return "", false, nil
				}
				r.out = append(r.out, '0')
				i = k
			default:
				r.out = append(r.out, '$')
				i++
			}
		case '#':
			if wordStart {
				for i < n && s[i] != '\n' {
					i++
				}
			} else {
				r.out = append(r.out, '#')
				i++
			}
		case '<':
			if c2 == '<' {
				if at(i+2) != '<' {
					return "", false, nil
				}
				r.out = append(r.out, "<<<"...)
				i += 3
			} else {
				r.out = append(r.out, '<')
				i++
			}
			wordStart = true
		case '(':
			if top == 'P' {
				ctx = append(ctx, 'P')
			}
			r.out = append(r.out, '(')
			wordStart = true
			i++
		case ')', '`':
			if c == ')' && top == 'P' || c == '`' && top == 'B' {
				ctx = ctx[:len(ctx)-1]
			}
			r.out = append(r.out, c)
			wordStart = false
			i++
		case '\n', '\r':
			r.out = append(r.out, ';')
			wordStart = true
			i++
		default:
			r.out = append(r.out, c)
			wordStart = strings.IndexByte(" \t;&|>", c) >= 0
			i++
		}
	}
	if len(ctx) > 0 {
		return "", false, nil
	}
	return dropEmpty(r.out), true, nil
}

// dropEmpty keeps an empty quoted string as `_` where it is a word of its own.
func dropEmpty(out []byte) string {
	var b strings.Builder
	at := func(i int) byte {
		if i >= 0 && i < len(out) {
			return out[i]
		}
		return 0
	}
	for i := 0; i < len(out); {
		if out[i] != empty {
			b.WriteByte(out[i])
			i++
			continue
		}
		k := i
		for at(k) == empty {
			k++
		}
		if boundary(at(i-1), "(") && boundary(at(k), ")") {
			b.WriteByte('_')
		}
		i = k
	}
	return b.String()
}
