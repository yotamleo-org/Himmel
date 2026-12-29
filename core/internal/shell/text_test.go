package shell

import (
	"reflect"
	"strings"
	"testing"
)

func TestTokenize(t *testing.T) {
	for _, c := range []struct {
		in         string
		words      []string
		separators []string
	}{
		{"a 'b c' \"d\"e", []string{"a", "b c", "de"}, []string{""}},
		{"a; b && c", []string{"a", "b", "c"}, []string{";", "&&", ""}},
		{"a \\\n b", []string{"a", "b"}, []string{""}},
		{"a # b", []string{"a"}, []string{""}},
	} {
		got, ok := Tokenize(c.in)
		if !ok {
			t.Errorf("%q: not readable", c.in)
			continue
		}
		var words []string
		for _, w := range got.Words {
			words = append(words, w.Text)
		}
		if !reflect.DeepEqual(words, c.words) || !reflect.DeepEqual(got.Separators, c.separators) {
			t.Errorf("%q: words %q, separators %q", c.in, words, got.Separators)
		}
	}
	for _, in := range []string{"a 'b", "a \"b", "a ${b-c}", "a ${b$c}", strings.Repeat("a", MaxTokenBytes+1)} {
		if _, ok := Tokenize(in); ok {
			t.Errorf("%.20q: readable", in)
		}
	}
}

func TestGlob(t *testing.T) {
	for _, c := range []struct {
		pattern, s string
		want       bool
	}{
		{"state", "state", true}, {"s*", "state", true}, {"*a*e", "state", true}, {"st?te", "state", true}, {"st?e", "state", false},
		{"st[a-c]te", "state", true}, {"st[!a]te", "state", false}, {"st[^b]te", "state", true}, {"[]s]tate", "state", true},
		{"[s", "[s", true}, {"[s", "s", false}, {`\*`, "*", true}, {`\*`, "a", false}, {"[[:alpha:]]", "a", true}, {"[[:digit:]]", "a", false},
		{"", "", true}, {"", "a", false}, {"?", "é", true},
	} {
		if got := Glob(c.pattern, c.s); got != c.want {
			t.Errorf("Glob(%q, %q) = %v", c.pattern, c.s, got)
		}
	}
}

func TestEREFollowsLocale(t *testing.T) {
	word := NewERE(`^[[:alnum:]]+[[:space:]]x$`)
	wide := LocaleFrom([]string{"LANG=C.UTF-8"})
	for _, c := range []struct {
		s         string
		inC, inU8 bool
	}{{"a x", true, true}, {"é\u00a0x", false, true}, {"\xff x", false, false}} {
		if got := word.Match(Locale{}, c.s); got != c.inC {
			t.Errorf("%q in C: %v", c.s, got)
		}
		if got := word.Match(wide, c.s); got != c.inU8 {
			t.Errorf("%q in UTF-8: %v", c.s, got)
		}
	}
	if m := NewERE(`(a|ab)(c|bcd)?`).Find(wide, "xabcd"); !reflect.DeepEqual(m, []string{"abcd", "a", "bcd"}) {
		t.Errorf("longest match: %q", m)
	}
}
