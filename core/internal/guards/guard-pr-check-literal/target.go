package prcheck

import (
	"regexp"
	"slices"
	"strings"
)

// namesTarget says that a word of the line has a last part that is, or as a
// pattern can match, a guarded script's file name.
func namesTarget(flat string) bool {
	for _, word := range strings.FieldsFunc(flat, func(r rune) bool { return strings.ContainsRune(" \t\n;&|()<>`=", r) }) {
		if strings.HasPrefix(word, "/") || strings.HasPrefix(word, "~") {
			continue
		}
		word = flattenBraces(word)
		if _, rest, found := strings.Cut(word, "{"); found && strings.Contains(rest, "}") {
			return true
		}
		parts := slices.DeleteFunc(strings.Split(word, "/"), func(p string) bool { return p == "" || p == "." })
		if len(parts) == 0 {
			continue
		}
		last := strings.ToLower(parts[len(parts)-1])
		if slices.ContainsFunc(targets, func(t string) bool { return canMatch(last, t) }) {
			return true
		}
	}
	return false
}

// flattenBraces rewrites a word from its last opening brace on, as the script does.
func flattenBraces(word string) string {
	for {
		open := strings.LastIndexByte(word, '{')
		if open < 0 {
			return word
		}
		content, rest, found := strings.Cut(word[open+1:], "}")
		if !found {
			return word
		}
		made := "*"
		if content != "" && !strings.Contains(content, ",") && !strings.Contains(content, "..") {
			made = "%" + content + "%"
		}
		word = word[:open] + made + rest
	}
}

// canMatch takes every bracket expression for any one character.
func canMatch(pattern, name string) bool {
	if pattern == name {
		return true
	}
	if !strings.ContainsAny(pattern, "*?[") {
		return false
	}
	var re strings.Builder
	re.WriteString("^")
	for i := 0; i < len(pattern); i++ {
		switch c := pattern[i]; c {
		case '*':
			re.WriteString(".*")
		case '?':
			re.WriteString(".")
		case '[':
			from := i + 1
			if from < len(pattern) && (pattern[from] == '!' || pattern[from] == '^') {
				from++
			}
			from++
			end := -1
			if from < len(pattern) {
				end = strings.IndexByte(pattern[from:], ']')
			}
			if end < 0 {
				re.WriteString(`\[`)
				continue
			}
			if strings.Contains(pattern[i+1:from+end], "[") {
				return true
			}
			re.WriteString(".")
			i = from + end
		default:
			re.WriteString(regexp.QuoteMeta(string(c)))
		}
	}
	re.WriteString("$")
	matched, err := regexp.MatchString(re.String(), name)
	return err != nil || matched
}
