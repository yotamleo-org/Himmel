package destructive

import (
	"regexp/syntax"
	"slices"
	"strings"
	"testing"

	"himmel/core/internal/shell"
)

const maxTexts = 4096

// texts lists every text re can match, or nil where they are not few.
func texts(re *syntax.Regexp) []string {
	join := func(left, right []string) []string {
		if left == nil || right == nil || len(left)*len(right) > maxTexts {
			return nil
		}
		var out []string
		for _, l := range left {
			for _, r := range right {
				out = append(out, l+r)
			}
		}
		return out
	}
	switch re.Op {
	case syntax.OpEmptyMatch, syntax.OpBeginText, syntax.OpEndText, syntax.OpBeginLine, syntax.OpEndLine:
		return []string{""}
	case syntax.OpLiteral:
		if re.Flags&syntax.FoldCase != 0 {
			return nil
		}
		return []string{string(re.Rune)}
	case syntax.OpCharClass:
		var out []string
		for i := 0; i < len(re.Rune); i += 2 {
			if re.Rune[i+1]-re.Rune[i] > 16 || len(out) > 64 {
				return nil
			}
			for r := re.Rune[i]; r <= re.Rune[i+1]; r++ {
				out = append(out, string(r))
			}
		}
		return out
	case syntax.OpCapture:
		return texts(re.Sub[0])
	case syntax.OpQuest:
		if sub := texts(re.Sub[0]); sub != nil {
			return append([]string{""}, sub...)
		}
		return nil
	case syntax.OpConcat:
		out := []string{""}
		for _, sub := range re.Sub {
			out = join(out, texts(sub))
		}
		return out
	case syntax.OpAlternate:
		var out []string
		for _, sub := range re.Sub {
			part := texts(sub)
			if part == nil || len(out)+len(part) > maxTexts {
				return nil
			}
			out = append(out, part...)
		}
		return out
	default:
		return nil
	}
}

// parts lists the links of a concatenation, nested ones included.
func parts(re *syntax.Regexp) []*syntax.Regexp {
	if re.Op != syntax.OpConcat {
		return []*syntax.Regexp{re}
	}
	var out []*syntax.Regexp
	for _, sub := range re.Sub {
		out = append(out, parts(sub)...)
	}
	return out
}

// holds proves that every match of re has one of the words in it.
func holds(re *syntax.Regexp, words []string) bool {
	each := func(all []string) bool {
		return len(all) > 0 && !slices.ContainsFunc(all, func(s string) bool {
			return !slices.ContainsFunc(words, func(w string) bool { return strings.Contains(s, w) })
		})
	}
	if each(texts(re)) {
		return true
	}
	switch re.Op {
	case syntax.OpCapture, syntax.OpPlus:
		return holds(re.Sub[0], words)
	case syntax.OpRepeat:
		return re.Min > 0 && holds(re.Sub[0], words)
	case syntax.OpAlternate:
		return !slices.ContainsFunc(re.Sub, func(sub *syntax.Regexp) bool { return !holds(sub, words) })
	case syntax.OpConcat:
		links := parts(re)
		for from, sub := range links {
			if holds(sub, words) {
				return true
			}
			if from+1 < len(links) && links[from+1].Op == syntax.OpAlternate &&
				!slices.ContainsFunc(links[from+1].Sub, func(branch *syntax.Regexp) bool {
					return !holds(&syntax.Regexp{Op: syntax.OpConcat, Sub: append([]*syntax.Regexp{sub}, parts(branch)...)}, words)
				}) {
				return true
			}
			run := []string{""}
			for _, next := range links[from:] {
				part := texts(next)
				if part == nil || len(run)*len(part) > maxTexts {
					break
				}
				var longer []string
				for _, l := range run {
					for _, r := range part {
						longer = append(longer, l+r)
					}
				}
				if run = longer; each(run) {
					return true
				}
			}
		}
	}
	return false
}

// A word that some match lacks would let a refused command through.
func TestEveryMatchHoldsANeededWord(t *testing.T) {
	claims := shell.Claims()
	for _, claim := range claims {
		for _, word := range claim.Needed() {
			if strings.ContainsFunc(word, func(r rune) bool { return r > 127 }) {
				t.Errorf("%q is not plain ASCII, and the expression reads runes where the word is sought in bytes", word)
			}
		}
		for _, wide := range []bool{false, true} {
			src, err := claim.Translated(wide)
			if err != nil {
				t.Fatal(err)
			}
			re, err := syntax.Parse(src, syntax.Perl)
			if err != nil {
				t.Fatal(err)
			}
			if !holds(re, claim.Needed()) {
				t.Errorf("a match without any of %q is possible: %s", claim.Needed(), claim)
			}
		}
	}
	if len(claims) < 50 {
		t.Errorf("only %d expressions name their words", len(claims))
	}
}

func TestHoldsSeesAMissingWord(t *testing.T) {
	for _, c := range []struct {
		src   string
		words []string
		want  bool
	}{
		{`(^|x)(iwr|irm)y`, []string{"iwr", "irm"}, true},
		{`(^|x)(iwr|irm|curl)y`, []string{"iwr", "irm"}, false},
		{`a(rm)?b`, []string{"rm"}, false},
		{`a(rm)*b`, []string{"rm"}, false},
		{`a(rm)+b`, []string{"rm"}, true},
		{`[a-z]m`, []string{"rm"}, false},
		{`r[m]x|term`, []string{"rm"}, true},
		{`(rm|)x`, []string{"rm"}, false},
		{`(?i)rm`, []string{"rm"}, false},
		{`x(repo[0-9]*y|release.*y)`, []string{"repo", "release"}, true},
		{`x(repo[0-9]*y|release.*y|rest.*y)`, []string{"repo", "release"}, false},
	} {
		re, err := syntax.Parse(c.src, syntax.Perl)
		if err != nil {
			t.Fatal(err)
		}
		if got := holds(re, c.words); got != c.want {
			t.Errorf("%s with %q: %v, want %v", c.src, c.words, got, c.want)
		}
	}
}
