package autoapprove

import (
	"regexp"
	"strings"
)

type scanned struct {
	segs   string
	mask   string
	escAmp bool
}

type word struct {
	value string
	home  bool
	tilde bool
	glob  bool
}

type resolved struct {
	tokens []string
	bin    string
	at     int
	jira   bool
	status string
}

const (
	statusEmpty  = "empty"
	statusSafe   = "safe"
	statusUnsafe = "unsafe"
	statusBin    = "bin"
)

var (
	jiraKey  = regexp.MustCompile(`^JIRA_PROJECT_KEY=[A-Z][A-Z0-9_]*$`)
	redirPre = regexp.MustCompile(`^([0-9]*|&)$`)
)

func at(s string, i int) byte {
	if i < 0 || i >= len(s) {
		return 0
	}
	return s[i]
}

func part(s string, i, n int) string {
	if i >= len(s) {
		return ""
	}
	return s[i:min(len(s), i+n)]
}

func fold(s string) string {
	var out strings.Builder
	var single, double, comment bool
	start := true
	for i := 0; i < len(s); {
		c := s[i]
		switch {
		case comment:
			out.WriteByte(c)
			if c == '\n' {
				comment, start = false, true
			}
			i++
		case single:
			out.WriteByte(c)
			single, start = c != '\'', false
			i++
		case c == '\'' && !double:
			out.WriteByte(c)
			single, start = true, false
			i++
		case c == '"':
			out.WriteByte(c)
			double, start = !double, false
			i++
		case c == '#' && !double && start:
			out.WriteByte(c)
			comment = true
			i++
		case c == '\\':
			j := i
			for at(s, j) == '\\' {
				j++
			}
			run, next := j-i, at(s, j)
			switch {
			case next == '\n' && run%2 == 1:
				out.WriteString(strings.Repeat(`\`, run-1))
				if run > 1 {
					start = false
				}
				i = j + 1
			case run%2 == 1 && (next == '\'' || next == '"'):
				out.WriteString(strings.Repeat(`\`, run))
				out.WriteByte(next)
				start = false
				i = j + 1
			default:
				out.WriteString(strings.Repeat(`\`, run))
				start = false
				i = j
			}
		default:
			out.WriteByte(c)
			start = strings.IndexByte(" \t\n;|&()<>", c) >= 0
			i++
		}
	}
	return out.String()
}

func flat(b byte) byte {
	if b == '\n' {
		return ' '
	}
	return b
}

func scan(s string) (scanned, bool) {
	var segs, mask strings.Builder
	var seg []byte
	var escAmp, escaped, comment bool
	state := byte(0)
	wordStart := true
	cut := func() {
		segs.Write(seg)
		segs.WriteByte('\n')
		seg = seg[:0]
	}
	for i := 0; i < len(s); {
		c := s[i]
		wasEscaped := escaped
		escaped = false
		if state == '\'' {
			seg = append(seg, flat(c))
			mask.WriteByte(' ')
			if c == '\'' {
				state = 0
			}
			wordStart = false
			i++
			continue
		}
		var next byte
		hasNext := i+1 < len(s)
		if hasNext {
			next = s[i+1]
		}
		if state == '"' {
			if c == '\\' {
				if next == '\n' {
					mask.WriteString("  ")
					i += 2
					continue
				}
				seg = append(seg, c)
				if hasNext {
					seg = append(seg, next)
				}
				mask.WriteString("  ")
				wordStart, escaped = false, true
				i += 2
				continue
			}
			seg = append(seg, flat(c))
			mask.WriteByte(' ')
			if c == '"' {
				state = 0
			}
			wordStart = false
			i++
			continue
		}
		if comment && c == '\n' {
			comment = false
			cut()
			mask.WriteByte(c)
			wordStart = true
			i++
			continue
		}
		switch c {
		case '\'', '"':
			seg = append(seg, c)
			if comment {
				mask.WriteByte(c)
			} else {
				state = c
				mask.WriteByte(' ')
			}
			wordStart = false
			i++
			continue
		case '#':
			if wordStart {
				comment = true
			}
			seg = append(seg, c)
			mask.WriteByte(c)
			wordStart = false
			i++
			continue
		case '\\':
			if comment {
				seg = append(seg, c)
				mask.WriteByte(c)
				wordStart = false
				i++
				continue
			}
			if next == '\n' {
				mask.WriteString("  ")
				i += 2
				continue
			}
			if next == '&' {
				escAmp = true
			}
			seg = append(seg, c)
			if hasNext {
				seg = append(seg, next)
			}
			mask.WriteString(`\ `)
			wordStart, escaped = false, true
			i += 2
			continue
		case ';', '\n':
			cut()
			mask.WriteByte(c)
			wordStart = true
			i++
			continue
		case '|':
			cut()
			mask.WriteByte('|')
			wordStart = true
			if next == '|' {
				mask.WriteByte('|')
				i += 2
			} else {
				i++
			}
			continue
		case '&':
			switch {
			case next == '&':
				cut()
				mask.WriteString("&&")
				wordStart = true
				i += 2
			case next == '>', !wasEscaped && (at(s, i-1) == '>' || at(s, i-1) == '<' || at(s, i-1) == '&'):
				seg = append(seg, c)
				mask.WriteByte('&')
				wordStart = false
				i++
			default:
				cut()
				mask.WriteByte('&')
				wordStart = true
				i++
			}
			continue
		}
		seg = append(seg, c)
		mask.WriteByte(c)
		wordStart = strings.IndexByte(" \t()<>", c) >= 0
		i++
	}
	if state != 0 {
		return scanned{}, false
	}
	segs.Write(seg)
	return scanned{segs.String(), mask.String(), escAmp}, true
}

func tokens(s string) ([]string, bool) {
	var out []string
	var w []byte
	state := byte(0)
	have := false
	for i := 0; i < len(s); {
		c := s[i]
		switch {
		case state == '\'':
			w, have = append(w, c), true
			if c == '\'' {
				state = 0
			}
			i++
		case c == '\\':
			next := part(s, i+1, 1)
			if state == 0 && (next == " " || next == "\t" || next == "\n") {
				w, have = append(w, c), true
				i++
				continue
			}
			w, have = append(append(w, c), next...), true
			i += 2
		case state == '"':
			w, have = append(w, c), true
			if c == '"' {
				state = 0
			}
			i++
		case c == '\'' || c == '"':
			state = c
			w, have = append(w, c), true
			i++
		case c == ' ' || c == '\t' || c == '\n':
			if have {
				out = append(out, string(w))
				w, have = w[:0], false
			}
			i++
		default:
			w, have = append(w, c), true
			i++
		}
	}
	if state != 0 {
		return nil, false
	}
	if have {
		out = append(out, string(w))
	}
	return out, true
}

func nameByte(b byte) bool {
	return b == '_' || (b >= '0' && b <= '9') || (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

func value(s string) (word, bool) {
	var w word
	var v []byte
	state := byte(0)
	depth, list := 0, false
	for i := 0; i < len(s); {
		c := s[i]
		if state == '\'' {
			if c == '\'' {
				state = 0
			} else {
				v = append(v, c)
			}
			i++
			continue
		}
		next := at(s, i+1)
		if state == 0 && c == '$' && (next == '\'' || next == '"') {
			return word{}, false
		}
		switch c {
		case '\'':
			if state == 0 {
				state = '\''
				i++
				continue
			}
		case '"':
			if state == '"' {
				state = 0
			} else {
				state = '"'
			}
			i++
			continue
		case '\\':
			if state == 0 {
				if i+1 >= len(s) {
					v = append(v, c)
					i++
				} else {
					v = append(v, next)
					i += 2
				}
				continue
			}
			if next == '$' || next == '`' || next == '"' || next == '\\' {
				v = append(v, next)
				i += 2
				continue
			}
		}
		if state == 0 {
			switch c {
			case '{':
				depth++
			case '}':
				if depth > 0 {
					depth--
					if list {
						return word{}, false
					}
				}
			case ',':
				list = list || depth > 0
			case '.':
				list = list || (depth > 0 && next == '.')
			case '*', '?', '[':
				w.glob = true
			}
		}
		if c == '~' && state == 0 && i == 0 {
			if i+1 >= len(s) || next == '/' || next == '\'' || next == '"' {
				w.tilde = true
			}
		}
		if c == '$' {
			if next == '(' {
				v = append(v, c)
				i++
				continue
			}
			n := 0
			switch {
			case part(s, i, 14) == "${USERPROFILE}":
				n = 14
			case part(s, i, 12) == "$USERPROFILE" && !nameByte(at(s, i+12)):
				n = 12
			case part(s, i, 7) == "${HOME}":
				n = 7
			case part(s, i, 5) == "$HOME" && !nameByte(at(s, i+5)):
				n = 5
			default:
				return word{}, false
			}
			v = append(v, s[i:i+n]...)
			w.home = true
			i += n
			continue
		}
		v = append(v, c)
		i++
	}
	if state != 0 {
		return word{}, false
	}
	w.value = string(v)
	return w, true
}

func braceExpands(s string) bool {
	state := byte(0)
	depth, list := 0, false
	for i := 0; i < len(s); {
		c := s[i]
		switch {
		case state == '\'':
			if c == '\'' {
				state = 0
			}
		case state == '"':
			if c == '\\' {
				i += 2
				continue
			}
			if c == '"' {
				state = 0
			}
		case c == '\'' || c == '"':
			state = c
		case c == '\\':
			i += 2
			continue
		case c == ' ' || c == '\t' || c == '\n':
			depth, list = 0, false
		case c == '{':
			depth++
		case c == '}':
			if depth > 0 {
				depth--
				if list {
					return true
				}
			}
		case c == ',':
			list = list || depth > 0
		case c == '.':
			list = list || (depth > 0 && at(s, i+1) == '.')
		}
		i++
	}
	return false
}

func letter(b byte) bool { return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') }

func resolve(seg string) resolved {
	a, ok := tokens(seg)
	if !ok {
		return resolved{at: -1, status: statusUnsafe}
	}
	r := resolved{tokens: a, at: -1}
	if len(a) == 0 {
		r.status = statusEmpty
		return r
	}
	i := 0
words:
	for i < len(a) {
		t := a[i]
		switch t {
		case "", "(", ")", "{", "}", "!", "do", "then", "else", "elif", "done", "fi", "esac", ";;", "if", "while", "until":
			i++
			continue
		case "for", "select":
			r.status = statusSafe
			return r
		case "case":
			r.status = statusUnsafe
			return r
		case "<", ">", ">>", "<<", "<<<", "&>", "&>>", "2>", "1>", "2>>", "<&", ">&":
			i += 2
			continue
		}
		switch {
		case (t[0] >= '0' && t[0] <= '9' && (at(t, 1) == '>' || at(t, 1) == '<')) || t[0] == '>' || t[0] == '<' || strings.HasPrefix(t, "&>"):
			i++
		case (letter(t[0]) || t[0] == '_') && strings.Contains(t, "="):
			locale := strings.HasPrefix(t, "LANG=") || strings.HasPrefix(t, "LANGUAGE=") || strings.HasPrefix(t, "TZ=") ||
				(strings.HasPrefix(t, "LC_") && at(t, 3) >= 'A' && at(t, 3) <= 'Z' && strings.Contains(t[4:], "="))
			switch {
			case locale:
				i++
			case jiraKey.MatchString(t):
				r.jira = true
				i++
			default:
				r.status = statusUnsafe
				return r
			}
		default:
			break words
		}
	}
	if i >= len(a) {
		r.status = statusSafe
		return r
	}
	w, ok := value(strings.TrimPrefix(strings.TrimPrefix(a[i], "("), "{"))
	switch {
	case !ok:
		r.status = statusUnsafe
	case w.value == "":
		r.status = statusSafe
	default:
		r.status, r.bin, r.at = statusBin, w.value, i
	}
	return r
}

func redirectWord(raw, cooked string) bool {
	i := strings.IndexAny(cooked, "<>")
	return raw == cooked && i >= 0 && redirPre.MatchString(cooked[:i])
}

func queueLock(seg string) bool {
	a, ok := tokens(seg)
	if !ok || len(a) < 3 {
		return false
	}
	i := 0
	if strings.HasPrefix(a[0], "HANDOVER_DIR=") {
		i = 1
	}
	return a[i] == "bash" && strings.Contains(strings.ReplaceAll(a[i+1], `"`, ""), "queue-lock.sh")
}
