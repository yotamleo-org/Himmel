package shell

import "unicode"

// Glob reports whether s matches a bash pattern: *, ?, [sets] and backslashes.
func Glob(pattern, s string) bool { return glob([]rune(pattern), []rune(s)) }

func glob(p, s []rune) bool {
	for len(p) > 0 {
		switch p[0] {
		case '*':
			for i := range len(s) + 1 {
				if glob(p[1:], s[i:]) {
					return true
				}
			}
			return false
		case '[':
			if n, in, ok := globSet(p, s); ok {
				if !in {
					return false
				}
				p, s = p[n:], s[1:]
				continue
			}
		case '\\':
			if len(p) > 1 {
				p = p[1:]
			}
		}
		if len(s) == 0 || (p[0] != s[0] && p[0] != '?') {
			return false
		}
		p, s = p[1:], s[1:]
	}
	return len(s) == 0
}

func globSet(p, s []rune) (size int, in, closed bool) {
	i := 1
	negated := i < len(p) && (p[i] == '!' || p[i] == '^')
	if negated {
		i++
	}
	found := false
	for first := true; i < len(p); first = false {
		if p[i] == ']' && !first {
			return i + 1, len(s) > 0 && found != negated, true
		}
		if class, n := globClass(p[i:]); n > 0 {
			found = found || (len(s) > 0 && class(s[0]))
			i += n
			continue
		}
		lo, n := globRune(p[i:])
		i += n
		hi := lo
		if i+1 < len(p) && p[i] == '-' && p[i+1] != ']' {
			hi, n = globRune(p[i+1:])
			i += 1 + n
		}
		found = found || (len(s) > 0 && s[0] >= lo && s[0] <= hi)
	}
	return 0, false, false
}

func globRune(p []rune) (rune, int) {
	if p[0] == '\\' && len(p) > 1 {
		return p[1], 2
	}
	return p[0], 1
}

func globClass(p []rune) (func(rune) bool, int) {
	if len(p) < 4 || p[0] != '[' || (p[1] != ':' && p[1] != '=' && p[1] != '.') {
		return nil, 0
	}
	for i := 2; i+1 < len(p); i++ {
		if p[i] != p[1] || p[i+1] != ']' {
			continue
		}
		name := p[2:i]
		if p[1] != ':' {
			return func(r rune) bool { return len(name) == 1 && r == name[0] }, i + 2
		}
		switch string(name) {
		case "alpha":
			return unicode.IsLetter, i + 2
		case "lower":
			return unicode.IsLower, i + 2
		case "upper":
			return unicode.IsUpper, i + 2
		case "digit":
			return func(r rune) bool { return r >= '0' && r <= '9' }, i + 2
		case "xdigit":
			return func(r rune) bool { return unicode.Is(unicode.ASCII_Hex_Digit, r) }, i + 2
		case "alnum", "word":
			return func(r rune) bool { return unicode.IsLetter(r) || unicode.IsDigit(r) || (r == '_' && len(name) == 4) }, i + 2
		case "space":
			return unicode.IsSpace, i + 2
		case "punct":
			return func(r rune) bool { return unicode.IsPunct(r) || unicode.IsSymbol(r) }, i + 2
		case "graph":
			return func(r rune) bool { return unicode.IsGraphic(r) && !unicode.IsSpace(r) }, i + 2
		case "print":
			return unicode.IsPrint, i + 2
		}
		return func(rune) bool { return false }, i + 2
	}
	return nil, 0
}
