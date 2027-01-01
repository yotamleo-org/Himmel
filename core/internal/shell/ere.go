package shell

import (
	"fmt"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"
)

// Where the two C libraries differ, this package follows darwin's.
const darwin = runtime.GOOS == "darwin"

const (
	utf8Alnum = `\p{L}\p{Nd}`
	utf8Space = `\t-\r \x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}`
)

type Locale struct {
	UTF8     bool
	Collated bool
}

func LocaleFrom(env []string) Locale {
	ctype := localeName(env, "LC_CTYPE")
	collate := localeName(env, "LC_COLLATE")
	_, charset, _ := strings.Cut(ctype, ".")
	charset, _, _ = strings.Cut(charset, "@")
	charset = strings.ReplaceAll(strings.ToLower(charset), "-", "")
	plain := collate == "" || collate == "C" || collate == "POSIX" || strings.HasPrefix(collate, "C.")
	return Locale{
		UTF8:     charset == "utf8" || (ctype == "UTF-8" && darwin),
		Collated: !plain && collate != "UTF-8" && darwin,
	}
}

func localeName(env []string, category string) string {
	for _, name := range []string{"LC_ALL", category, "LANG"} {
		if v, _ := Lookup(env, name); v != "" {
			return v
		}
	}
	return ""
}

func Lookup(env []string, name string) (string, bool) {
	for i := len(env) - 1; i >= 0; i-- {
		if v, ok := strings.CutPrefix(env[i], name+"="); ok {
			return v, true
		}
	}
	return "", false
}

func (l Locale) IsSpace(r rune) bool {
	if r == ' ' || (r >= '\t' && r <= '\r') {
		return true
	}
	if !l.UTF8 || r < 0xa0 {
		return false
	}
	return r == 0xa0 || r == 0x1680 || (r >= 0x2000 && r <= 0x200a) ||
		r == 0x2028 || r == 0x2029 || r == 0x202f || r == 0x205f || r == 0x3000
}

func (l Locale) IsAlnum(r rune) bool {
	if r < utf8.RuneSelf {
		return (r >= '0' && r <= '9') || (r|0x20 >= 'a' && r|0x20 <= 'z')
	}
	return l.UTF8 && r != utf8.RuneError && (unicode.IsLetter(r) || unicode.Is(unicode.Nd, r))
}

// Unsure says that s holds a character for which this package gives no answer:
// white space other than space, tab and newline, on every system, and off a Mac
// the combining marks and letter numbers glibc also counts as [[:alnum:]].
func (l Locale) Unsure(s string) bool {
	return strings.ContainsFunc(s, func(r rune) bool {
		if r != ' ' && r != '\t' && r != '\n' && unicode.IsSpace(r) {
			return true
		}
		return l.UTF8 && !darwin && r >= utf8.RuneSelf && unicode.In(r, unicode.Other_Alphabetic, unicode.Nl)
	})
}

func (l Locale) IsUpper(r rune) bool {
	if l.Collated {
		return (r >= 'A' && r <= 'Z') || (r > 'a' && r <= 'z')
	}
	return r >= 'A' && r <= 'Z'
}

func (l Locale) IsLower(r rune) bool {
	if l.Collated {
		return (r >= 'a' && r <= 'z') || (r >= 'A' && r < 'Z')
	}
	return r >= 'a' && r <= 'z'
}

func (l Locale) TrimSpaceLeft(s string) string {
	return strings.TrimLeftFunc(s, l.IsSpace)
}

func (l Locale) TrimSpaceRight(s string) string {
	return strings.TrimRightFunc(s, l.IsSpace)
}

func (l Locale) HasSpace(s string) bool {
	return strings.ContainsFunc(s, l.IsSpace)
}

type ERE struct {
	src  string
	any  []string
	once [2]sync.Once
	re   [2]*regexp.Regexp
}

func NewERE(src string) *ERE { return &ERE{src: src} }

// Needs names strings of which every match holds at least one. A text without
// them is answered before the expression is compiled, which takes far longer
// than asking it. A test proves each claim.
func (e *ERE) Needs(any ...string) *ERE {
	e.any = any
	claims = append(claims, e)
	return e
}

var claims []*ERE

// Claims lists every expression with Needs, for the test that proves them.
func Claims() []*ERE { return claims }

func (e *ERE) Needed() []string { return e.any }

func (e *ERE) Translated(wide bool) (string, error) { return translate(e.src, wide) }

func (e *ERE) may(s string) bool {
	return len(e.any) == 0 || slices.ContainsFunc(e.any, func(w string) bool { return strings.Contains(s, w) })
}

func (e *ERE) String() string { return e.src }

func (e *ERE) compiled(l Locale) *regexp.Regexp {
	i := 0
	if l.UTF8 {
		i = 1
	}
	e.once[i].Do(func() {
		src, err := translate(e.src, l.UTF8)
		if err != nil {
			panic(err)
		}
		e.re[i] = regexp.MustCompile(src)
		e.re[i].Longest()
	})
	return e.re[i]
}

func Readable(l Locale, s string) bool { return !l.UTF8 || utf8.ValidString(s) }

func (e *ERE) Match(l Locale, s string) bool {
	return Readable(l, s) && e.may(s) && e.compiled(l).MatchString(s)
}

func (e *ERE) Find(l Locale, s string) []string {
	if !Readable(l, s) || !e.may(s) {
		return nil
	}
	return e.compiled(l).FindStringSubmatch(s)
}

var interval = regexp.MustCompile(`^\{[0-9]+(,[0-9]*)?\}`)

func translate(src string, wide bool) (string, error) {
	var b strings.Builder
	b.WriteString("(?s)")
	for i := 0; i < len(src); {
		switch c := src[i]; c {
		case '\\':
			if i+1 == len(src) {
				return "", fmt.Errorf("pattern ends in a backslash: %q", src)
			}
			_, n := utf8.DecodeRuneInString(src[i+1:])
			b.WriteString(regexp.QuoteMeta(src[i+1 : i+1+n]))
			i += 1 + n
		case '[':
			n, err := translateBracket(&b, src[i:], wide)
			if err != nil {
				return "", err
			}
			i += n
		case '{', '}', ']':
			if m := interval.FindString(src[i:]); m != "" && i > 0 {
				b.WriteString(m)
				i += len(m)
				continue
			}
			b.WriteByte('\\')
			b.WriteByte(c)
			i++
		default:
			b.WriteByte(c)
			i++
		}
	}
	return b.String(), nil
}

func translateBracket(b *strings.Builder, src string, wide bool) (int, error) {
	i := 1
	b.WriteByte('[')
	if i < len(src) && src[i] == '^' {
		b.WriteByte('^')
		i++
	}
	for first := true; i < len(src); first = false {
		if src[i] == ']' && !first {
			b.WriteByte(']')
			return i + 1, nil
		}
		if strings.HasPrefix(src[i:], "[:") {
			end := strings.Index(src[i:], ":]")
			if end < 0 {
				return 0, fmt.Errorf("unclosed class in %q", src)
			}
			switch class := src[i+2 : i+end]; {
			case class == "alnum" && wide:
				b.WriteString(utf8Alnum)
			case class == "space" && wide:
				b.WriteString(utf8Space)
			case class == "alnum" || class == "space" || class == "blank":
				b.WriteString(src[i : i+end+2])
			default:
				return 0, fmt.Errorf("unknown class %q", class)
			}
			i += end + 2
			continue
		}
		lo, n := utf8.DecodeRuneInString(src[i:])
		i += n
		fmt.Fprintf(b, `\x{%x}`, lo)
		if i+1 < len(src) && src[i] == '-' && src[i+1] != ']' {
			hi, m := utf8.DecodeRuneInString(src[i+1:])
			fmt.Fprintf(b, `-\x{%x}`, hi)
			i += 1 + m
		}
	}
	return 0, fmt.Errorf("unclosed bracket in %q", src)
}
