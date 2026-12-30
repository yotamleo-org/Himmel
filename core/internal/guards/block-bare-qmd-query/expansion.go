package bareqmd

import (
	"regexp"
	"strconv"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

func expansionDepth(env []string) (int, bool) {
	v, _ := shell.Lookup(env, "GUARD_EXPANSION_DEPTH")
	if v == "" || strings.Trim(v, "0123456789") != "" {
		return 0, true
	}
	n, err := strconv.Atoi(v)
	return n, err == nil && n < 4 && len(v) == 1
}

// tail is where the braceless :t and [1,-3] tails after a name end.
func tail(s string, i int) int {
	for i < len(s) {
		switch {
		case s[i] == ':' && i+1 < len(s) && letter(s[i+1]):
			i += 2
		case s[i] == '[' && strings.IndexByte(s[i+1:], ']') >= 0:
			i += 2 + strings.IndexByte(s[i+1:], ']')
		default:
			return i
		}
	}
	return i
}

func letter(b byte) bool { return b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' }

// expansionEnd is where the `$name` at i ends, tails included; -1 when none does.
func expansionEnd(s string, i int) int {
	if i+1 >= len(s) || s[i] != '$' {
		return -1
	}
	switch b := s[i+1]; {
	case b == '_' || letter(b):
		j := i + 2
		for j < len(s) && word(s[j]) {
			j++
		}
		return tail(s, j)
	case b >= '0' && b <= '9' || strings.IndexByte("@*#?!", b) >= 0:
		return tail(s, i+2)
	}
	return -1
}

// escaped is where an escaped `$name` before a quote ends: at the quote.
func escaped(s string, i int) int {
	if i >= len(s) || s[i] != '\\' {
		return -1
	}
	if j := expansionEnd(s, i+1); j >= 0 && j < len(s) && s[j] == '"' {
		return j
	}
	return -1
}

// strip is the sed program: at each place the longest of its three patterns.
func strip(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); {
		pair := s[i] == '\\' && i+1 < len(s) && s[i+1] != '$'
		keep, end := 0, -1
		if i == 0 {
			end = escaped(s, i)
		}
		switch {
		case pair:
			if j := escaped(s, i+2); j >= 0 {
				keep, end = 2, j
			}
		case s[i] != '$' && s[i] != '\\':
			if j := escaped(s, i+1); j >= 0 {
				keep, end = 1, j
			}
		}
		switch {
		case end >= 0:
			b.WriteString(s[i : i+keep])
			b.WriteByte('"')
			i = end + 1
		case pair:
			b.WriteString(s[i : i+2])
			i += 2
		default:
			if j := expansionEnd(s, i); j >= 0 {
				i = j
				continue
			}
			b.WriteByte(s[i])
			i++
		}
	}
	return b.String()
}

const (
	stripMode = iota
	countMode
	defaultsMode
	allMode
)

const plainInBraces = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:+=?#%/@*^,.~ -}"

var defaultWord = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*:?[-=+]`)

// braces is the awk program: it drops each ${...}, or keeps its default word.
func braces(s string, mode, mask int) (string, int) {
	var out []byte
	n, k := len(s), 0
	at := func(i int) byte {
		if i < n {
			return s[i]
		}
		return 0
	}
	var hard, eb, chk bool
	ol := 0
	var quotes []byte
	var parens []int
	for i := 0; i < n; {
		if chk && len(out) == ol && s[i] == '"' && (ol < 2 || out[ol-2] != '$') && ol > 0 {
			out = out[:ol-1]
		}
		chk = false
		c := s[i]
		switch {
		case c == '$' && at(i+1) == '{':
			depth := 1
			i += 2
			var q byte
			bt := false
			h0 := hard
			hard = false
			start := i
			chk, eb, ol = eb, false, len(out)
			quotes, parens = quotes[:0], parens[:0]
			for i < n && depth > 0 {
				c = s[i]
				if !(c == '$' && at(i+1) == '{') && strings.IndexByte(plainInBraces, c) < 0 {
					hard = true
				}
				top := len(parens) - 1
				switch {
				case q == '\'':
					if c == '\'' {
						q = 0
					}
				case c == '\\':
					i++
				case bt:
					if c == '`' {
						bt = false
					}
				case c == '`':
					bt, hard = true, true
				case c == '\'' && q == 0:
					q = '\''
				case c == '"':
					if q == '"' {
						q = 0
					} else {
						q = '"'
					}
				case c == '$' && at(i+1) == '(':
					quotes, parens = append(quotes, q), append(parens, 0)
					q = 0
					i++
					hard = true
				case top >= 0 && q == 0 && c == '(':
					parens[top]++
				case top >= 0 && q == 0 && c == ')':
					if parens[top] > 0 {
						parens[top]--
					} else {
						q = quotes[top]
						quotes, parens = quotes[:top], parens[:top]
					}
				case top < 0 && q == 0 && c == '$' && at(i+1) == '{':
					depth++
					i++
				case top < 0 && q == 0 && c == '}':
					depth--
				}
				i++
			}
			if depth > 0 {
				hard = true
			} else if !hard && mode != stripMode {
				body := s[start : i-1]
				if m := defaultWord.FindString(body); m != "" {
					if mode == allMode || (mode == defaultsMode && k < 62 && mask>>k&1 == 1) {
						out = append(out, body[len(m):]...)
					}
					k++
					hard = h0
					continue
				}
			}
			if h0 {
				hard = true
			}
			if mode == defaultsMode || mode == allMode {
				out = append(out, s[start-2:min(i, n)]...)
			}
		case c == '\\' && at(i+1) == '$':
			out = append(out, c)
			eb = at(i+2) == '{'
			i++
		case c == '\\':
			out = append(out, s[i:min(i+2, n)]...)
			i += 2
		default:
			out = append(out, c)
			i++
		}
	}
	return string(out), k
}

const rereadRefusal = `
    Cause: this guard cannot know what a variable holds, so it also reads the command with every $name and ${…} removed or set to its default word; an escaped \$ and a $ inside single quotes are removed too, because one shell level down (eval, bash -c, a backtick) they expand again. That reading was refused; when the line above it is the guard-unwrap quoting line, the removal left quotes that no longer pair up.
    Retry with no $ in the command text: write a literal $ in a regex as [$] (grep 'a[$]{b'), or write the pattern to a file with the Write tool and pass the file (grep -f <file>); spell a variable's value out instead of $NAME; edit a file with the Edit tool.
    Single-run bypass: the operator runs the command once in their own terminal, where no hook runs.
`

// recheck reads the command again with its expansions removed or defaulted.
func (c *check) recheck(cmd string, depth int) (guards.Decision, error) {
	if !c.single {
		return guards.Decision{}, noAnswer("several calls in one input")
	}
	line := strings.ReplaceAll(cmd, "\n", "\x01")
	back := func(s string) string { return strings.TrimRight(strings.ReplaceAll(s, "\x01", "\n"), "\n") }
	stripped, _ := braces(strip(line), stripMode, 0)
	_, count := braces(line, countMode, 0)
	forms := []string{back(stripped)}
	mask, full := 1, 0
	switch {
	case count > 5:
		all, _ := braces(line, allMode, 0)
		forms = append(forms, back(all))
	case count > 0:
		full = 1<<count - 1
	}
	for ; mask <= full; mask++ {
		form, _ := braces(line, defaultsMode, mask)
		forms = append(forms, back(form))
	}
	for _, form := range forms {
		if form == cmd || form == "" {
			continue
		}
		if len(form) >= maxArgument {
			return guards.Decision{}, noAnswer("very long re-read")
		}
		child := &check{input: c.input, script: c.script, tool: c.tool, single: true}
		d, err := child.judge(form, depth+1)
		if err != nil {
			return guards.Decision{}, err
		}
		if d.Refuse {
			if depth+1 >= 4 {
				return guards.Decision{}, noAnswer("expansion depth")
			}
			return guards.Refuse(strings.TrimRight(d.Message, "\n") + "\n" +
				"    (denied with its variable expansions removed or defaulted — a variable that expands to nothing, or to its default word, leaves this command; rc=2)" +
				rereadRefusal), nil
		}
	}
	return guards.Decision{}, nil
}
