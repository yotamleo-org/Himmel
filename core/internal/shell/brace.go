package shell

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

const braceCap = 64

// These are also exercised against grep -E in TestRegexParity.
var (
	sequence    = regexp.MustCompilePOSIX(`^(-?[0-9]+\.\.-?[0-9]+|[A-Za-z]\.\.[A-Za-z])(\.\.-?[0-9]+)?$`)
	tildePrefix = regexp.MustCompilePOSIX(`^([A-Za-z_][A-Za-z0-9_]*=)?~`)
)

func terms(s string) ([]string, bool) {
	if !sequence.MatchString(s) {
		return nil, true
	}
	parts := strings.Split(s, "..")
	for _, p := range parts {
		if len(strings.TrimPrefix(p, "-")) > 6 {
			return nil, false
		}
	}
	step := 1
	if len(parts) == 3 {
		step, _ = strconv.Atoi(strings.TrimPrefix(parts[2], "-"))
		step = max(1, step)
	}
	x, err := strconv.Atoi(parts[0])
	y, _ := strconv.Atoi(parts[1])
	letters := err != nil
	width := 0
	if letters {
		x, y = int(parts[0][0]), int(parts[1][0])
	} else {
		for _, p := range parts[:2] {
			digits := strings.TrimPrefix(p, "-")
			if len(digits) > 1 && digits[0] == '0' {
				width = max(len(parts[0]), len(parts[1]))
			}
		}
	}
	if x > y {
		step = -step
	}
	count := (y-x)/step + 1
	if count > braceCap {
		return nil, false
	}
	out := make([]string, count)
	for i := range out {
		if letters {
			out[i] = protect(string(rune(x)))
		} else {
			out[i] = fmt.Sprintf("%0*d", width, x)
		}
		x += step
	}
	return out, true
}

// A marker quotes the next character, so only live delimiters split a group.
func braceGroup(s string, start int) (int, []string, bool) {
	depth, last := 0, start+1
	var parts []string
	for i := last; i < len(s); i++ {
		switch s[i] {
		case marker:
			i++
		case '{':
			depth++
		case ',':
			if depth == 0 {
				parts = append(parts, s[last:i])
				last = i + 1
			}
		case '}':
			if depth > 0 {
				depth--
				continue
			}
			if len(parts) > 0 {
				return i, append(parts, s[last:i]), true
			}
			values, ok := terms(s[last:i])
			return i, values, ok
		}
	}
	return -1, nil, true
}

// Bound the whole worklist before copying prefixes or suffixes. A product
// such as {a,b}{c,d} consumes four slots, even across nested groups.
func braces(s string) ([]string, bool) {
	words := []string{s}
	for i := 0; i < len(words); {
		word := words[i]
		expanded := false
		for j := 0; j < len(word); j++ {
			if word[j] == marker {
				j++
				continue
			}
			if word[j] != '{' {
				continue
			}
			end, parts, ok := braceGroup(word, j)
			if !ok || len(words)-1+len(parts) > braceCap {
				return nil, false
			}
			if end < 0 {
				break
			}
			if len(parts) == 0 {
				continue
			}
			for k := range parts {
				parts[k] = word[:j] + parts[k] + word[end+1:]
			}
			words = append(words[:i], append(parts, words[i+1:]...)...)
			expanded = true
			break
		}
		if !expanded {
			i++
		}
	}
	return words, true
}
