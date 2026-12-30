package shell

import "strings"

// ReplaceAll puts what with returns in place of every match. groups holds the
// match and its groups.
func (e *ERE) ReplaceAll(l Locale, s string, with func(groups []string) string) string {
	if !Readable(l, s) {
		return s
	}
	var b strings.Builder
	last := 0
	for _, at := range e.compiled(l).FindAllStringSubmatchIndex(s, -1) {
		groups := make([]string, len(at)/2)
		for i := range groups {
			if at[2*i] >= 0 {
				groups[i] = s[at[2*i]:at[2*i+1]]
			}
		}
		b.WriteString(s[last:at[0]])
		b.WriteString(with(groups))
		last = at[1]
	}
	return b.String() + s[last:]
}
