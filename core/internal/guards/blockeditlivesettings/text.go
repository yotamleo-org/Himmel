package blockeditlivesettings

import (
	"runtime"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

const blanks = " \t\n"

func (g *guard) size(s string) int {
	if g.loc.UTF8 {
		return utf8.RuneCountInString(s)
	}
	return len(s)
}

func (g *guard) ch(s string, i int) string {
	if i < 0 || i >= len(s) {
		return ""
	}
	if s[i] < utf8.RuneSelf || !g.loc.UTF8 {
		return s[i : i+1]
	}
	_, n := utf8.DecodeRuneInString(s[i:])
	return s[i : i+n]
}

func (g *guard) chars(s string, n int) string {
	i := 0
	for ; n > 0 && i < len(s); n-- {
		i += len(g.ch(s, i))
	}
	return s[:i]
}

func (g *guard) lastCh(s string) string {
	if s == "" {
		return ""
	}
	if s[len(s)-1] < utf8.RuneSelf || !g.loc.UTF8 {
		return s[len(s)-1:]
	}
	_, n := utf8.DecodeLastRuneInString(s)
	return s[len(s)-n:]
}

func at(s string, i int) byte {
	if i < 0 || i >= len(s) {
		return 0
	}
	return s[i]
}

func in(c byte, set string) bool { return c != 0 && strings.IndexByte(set, c) >= 0 }

func anyOf(s, set string) bool { return strings.ContainsAny(s, set) }

func oneOf(s string, list ...string) bool { return slices.Contains(list, s) }

// lower is `tr '[:upper:]' '[:lower:]'`. The GNU program knows ASCII only.
func (g *guard) lower(s string) string {
	if !g.tools.UTF8 || runtime.GOOS != "darwin" {
		return lowerASCII(s)
	}
	return strings.Map(unicode.ToLower, s)
}

func lowerASCII(s string) string {
	if !strings.ContainsFunc(s, func(r rune) bool { return r >= 'A' && r <= 'Z' }) {
		return s
	}
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c + 'a' - 'A'
		}
	}
	return string(b)
}

func before(s, sep string) string {
	b, _, _ := strings.Cut(s, sep)
	return b
}

func after(s, sep string) string {
	if _, a, ok := strings.Cut(s, sep); ok {
		return a
	}
	return s
}

func base(s string) string { return s[strings.LastIndexByte(s, '/')+1:] }

func shortDir(s string) string {
	if i := strings.LastIndexByte(s, '/'); i >= 0 {
		return s[:i]
	}
	return s
}

func dirname(s string) string {
	t := strings.TrimRight(s, "/")
	if t == "" {
		if s == "" {
			return "."
		}
		return "/"
	}
	i := strings.LastIndexByte(t, '/')
	if i < 0 {
		return "."
	}
	if t = strings.TrimRight(t[:i], "/"); t == "" {
		return "/"
	}
	return t
}

func basename(s string) string {
	t := strings.TrimRight(s, "/")
	if t == "" && s != "" {
		return "/"
	}
	return base(t)
}

func drop(s, set string) string {
	if !strings.ContainsAny(s, set) {
		return s
	}
	return strings.Map(func(r rune) rune {
		if strings.ContainsRune(set, r) {
			return -1
		}
		return r
	}, s)
}

func chomp(s string) string { return strings.TrimRight(s, "\n") }

func words(s string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return strings.ContainsRune(blanks, r) })
}

func star(pattern, s string) bool {
	parts := strings.Split(pattern, "*")
	if len(parts) == 1 {
		return pattern == s
	}
	first, last := parts[0], parts[len(parts)-1]
	if len(s) < len(first)+len(last) || !strings.HasPrefix(s, first) || !strings.HasSuffix(s, last) {
		return false
	}
	s = s[len(first) : len(s)-len(last)]
	for _, p := range parts[1 : len(parts)-1] {
		_, rest, ok := strings.Cut(s, p)
		if !ok {
			return false
		}
		s = rest
	}
	return true
}

func anyStar(s string, patterns ...string) bool {
	return slices.ContainsFunc(patterns, func(p string) bool { return star(p, s) })
}

func (g *guard) followed(s, part string, ok func(string) bool) bool {
	for i := 0; ; {
		n := strings.Index(s[i:], part)
		if n < 0 {
			return false
		}
		i += n
		if c := g.ch(s, i+len(part)); c != "" && ok(c) {
			return true
		}
		i++
	}
}

func (g *guard) isSpace(c string) bool {
	r, _ := utf8.DecodeRuneInString(c)
	return c != "" && g.loc.IsSpace(r)
}

func isDigit(c string) bool { return len(c) == 1 && c[0] >= '0' && c[0] <= '9' }

func (g *guard) lowerLetter(c string) bool {
	if len(c) == 1 {
		return g.loc.IsLower(rune(c[0]))
	}
	return c != "" && g.loc.Collated && collatedLetter(c)
}

func (g *guard) letter(c string) bool {
	if len(c) == 1 {
		return c[0]|0x20 >= 'a' && c[0]|0x20 <= 'z'
	}
	return c != "" && g.loc.Collated && collatedLetter(c)
}

func (g *guard) only(s string, class func(string) bool, extra string) bool {
	for i := 0; i < len(s); {
		c := g.ch(s, i)
		if !class(c) && !isDigit(c) && !strings.Contains(extra, c) {
			return false
		}
		i += len(c)
	}
	return true
}

func (g *guard) lowerAssign(s string) bool {
	c := g.ch(s, 0)
	return (c == "_" || g.lowerLetter(c)) && strings.Contains(s[len(c):], "=")
}

func (g *guard) trimLeft(s string) string { return g.loc.TrimSpaceLeft(s) }

func (g *guard) firstWord(s string) string {
	if i := strings.IndexFunc(s, g.loc.IsSpace); i >= 0 {
		return s[:i]
	}
	return s
}

func (g *guard) absolute(s string) bool {
	if at(s, 0) == '/' {
		return true
	}
	c := g.ch(s, 0)
	return g.letter(c) && at(s, len(c)) == ':' && in(at(s, len(c)+1), `/\`)
}

func firstMatch(s, part, with string) string {
	if part == "" {
		return s
	}
	return strings.Replace(s, part, with, 1)
}

func perLine(s string, f func(string) string) string {
	lines := strings.Split(s, "\n")
	for i, l := range lines {
		lines[i] = f(l)
	}
	return chomp(strings.Join(lines, "\n"))
}

// collated holds the letters beyond ASCII that macOS sorts into [A-Za-z] in a
// language locale such as en_US.UTF-8, as first and last of each run.
var collated = [...][2]rune{
	{0xaa, 0xaa}, {0xba, 0xba}, {0xc0, 0xd6}, {0xd8, 0xdd}, {0xdf, 0xf6}, {0xf8, 0xfd}, {0xff, 0x148}, {0x14a, 0x178},
	{0x17f, 0x183}, {0x186, 0x18c}, {0x18e, 0x1a6}, {0x1a9, 0x1b4}, {0x1be, 0x1be}, {0x1c4, 0x1ed}, {0x1f0, 0x1f6},
	{0x1f8, 0x223}, {0x226, 0x23f}, {0x243, 0x28f}, {0x299, 0x2a0}, {0x2a3, 0x2ab}, {0x2ae, 0x2b8}, {0x2e0, 0x2e3},
	{0x1d00, 0x1d21}, {0x1d2c, 0x1d5b}, {0x1d62, 0x1d65}, {0x1d6b, 0x1d75}, {0x1d77, 0x1d77}, {0x1d79, 0x1d8d},
	{0x1d8f, 0x1d99}, {0x1d9b, 0x1dbb}, {0x1e00, 0x1e8f}, {0x1e96, 0x1eff}, {0x2071, 0x2071}, {0x207f, 0x207f},
	{0x2090, 0x209c}, {0x212a, 0x212b}, {0x2132, 0x2132}, {0x214e, 0x214e}, {0x2160, 0x217f}, {0x2183, 0x2184},
	{0x2c60, 0x2c6a}, {0x2c6d, 0x2c7e}, {0xa726, 0xa729}, {0xa730, 0xa761}, {0xa771, 0xa777}, {0xa779, 0xa787},
	{0xa78d, 0xa78e}, {0xa790, 0xa7c5}, {0xa7c7, 0xa7ca}, {0xa7d0, 0xa7d1}, {0xa7d6, 0xa7d9}, {0xa7f2, 0xa7ff},
	{0xab30, 0xab5a}, {0xab5c, 0xab5f}, {0xab62, 0xab62}, {0xab64, 0xab64}, {0xab66, 0xab69}, {0xfb00, 0xfb06},
	{0xff21, 0xff39}, {0xff41, 0xff59},
}

func collatedLetter(c string) bool {
	r, _ := utf8.DecodeRuneInString(c)
	return slices.ContainsFunc(collated[:], func(run [2]rune) bool { return r >= run[0] && r <= run[1] })
}
