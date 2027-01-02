package destructive

import (
	"os"
	"slices"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/shell"
)

const maxHeredocs = 8

func isPathByte(b byte) bool {
	return (b >= '0' && b <= '9') || (b|0x20 >= 'a' && b|0x20 <= 'z') || strings.IndexByte("._-", b) >= 0
}

func (c *check) scratchOnly() bool {
	if c.tool != "Bash" || c.home == "" {
		return false
	}
	rest, ok := strings.CutPrefix(c.loc.TrimSpaceRight(c.cmd), "rm ")
	if !ok || strings.HasPrefix(rest, " ") || strings.HasSuffix(rest, " ") {
		return false
	}
	operands, ended := 0, false
	for w := range strings.SplitSeq(rest, " ") {
		if w == "" {
			return false
		}
		for i := range len(w) {
			if !isPathByte(w[i]) && w[i] != '/' && w[i] != '~' {
				return false
			}
		}
		if !ended {
			if w == "--" {
				ended = true
				continue
			}
			if w == "--recursive" || w == "--force" || w == "--verbose" {
				continue
			}
			if w[0] == '-' {
				if len(w) == 1 || strings.Trim(w[1:], "rRfvI") != "" {
					return false
				}
				continue
			}
		}
		if !c.scratchPath(w) {
			return false
		}
		operands++
	}
	return operands > 0
}

func (c *check) scratchPath(p string) bool {
	if tail, ok := strings.CutPrefix(p, "~/"); ok {
		p = c.home + "/" + tail
	}
	if !strings.HasPrefix(p, "/") {
		return false
	}
	p = strings.TrimSuffix(p, "/")
	probe := p + "/"
	if strings.Contains(probe, "//") || strings.Contains(probe, "/./") || strings.Contains(probe, "/../") {
		return false
	}
	tail, ok := strings.CutPrefix(p, c.home+"/himmel_tmp/")
	if !ok || !shell.Readable(c.loc, p) {
		return false
	}
	first, _, _ := strings.Cut(tail, "/")
	if first == "" {
		return false
	}
	for i := range len(first) {
		if !isPathByte(first[i]) {
			return false
		}
	}
	at := ""
	for part := range strings.SplitSeq(p[1:], "/") {
		at += "/" + part
		if info, err := os.Lstat(at); err == nil && info.Mode()&os.ModeSymlink != 0 {
			return false
		}
	}
	return true
}

var buildNames = strings.Fields(`
	node_modules bower_components .next .nuxt .svelte-kit .turbo .parcel-cache .cache
	__pycache__ .pytest_cache .mypy_cache .ruff_cache .tox .nyc_output
	dist build target coverage htmlcov venv .venv
	package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb`)

// buildFolders reports a removal the script may allow once it has asked the disk and git.
func buildFolders(cmd string) bool {
	first, _, _ := strings.Cut(cmd, "&&")
	if strings.HasPrefix(first, "find .") && (strings.Contains(first, "__pycache__") || strings.Contains(first, "*.py")) {
		return strings.Contains(first, " -exec rm ") || strings.Contains(first, " -delete")
	}
	words, ok := strings.CutPrefix(first, "rm ")
	if !ok {
		return false
	}
	for w := range strings.FieldsSeq(words) {
		for part := range strings.SplitSeq(w, "/") {
			if slices.Contains(buildNames, part) {
				return true
			}
		}
	}
	return false
}

func (c *check) removals() (long bool) {
	plain := plainText.Match(c.loc, c.lower)
	pats := rmBroad
	if plain {
		pats = rmPlain
	}
	raw, scrubbed := "", c.lower
	if strings.Contains(c.lower, "<<") {
		raw = c.withoutBodies()
		scrubbed = strings.ReplaceAll(raw, "\n", ";")
	}
	if pats.short.Match(c.loc, scrubbed) {
		deny("recursive rm")
	}
	long = pats.long.Match(c.loc, scrubbed)
	joined := scrubbed
	if c.joined != c.lower {
		if strings.Contains(c.lower, "<<") {
			if strings.Contains(c.cmd, "\\\r\n") {
				raw = strings.ReplaceAll(raw, "\\\n\n", "")
			}
			joined = strings.ReplaceAll(strings.ReplaceAll(raw, "\\\n", ""), "\n", ";")
		} else {
			joined = c.joined
		}
	}
	sources := []string{scrubbed}
	if joined != scrubbed {
		sources = append(sources, joined)
	}
	if strings.Contains(joined, "$") {
		if s := c.stripExpansions(joined); s != joined {
			sources = append(sources, s)
		}
	}
	for _, src := range sources {
		if c.removal(src, pats, plain) {
			long = true
		}
	}
	for _, src := range sources {
		if pats.continued.Match(c.loc, src) {
			deny("recursive rm (line continuation)")
		}
	}
	return long
}

var unquote = strings.NewReplacer(`"`, "", "'", "", `\`, "")

func stripQuotes(s string) string { return unquote.Replace(s) }

func (c *check) removal(src string, pats rmPatterns, plain bool) (long bool) {
	if rmAnsiEscape.Match(c.loc, src) {
		deny("recursive rm (ANSI-C escape in rm argument)")
	}
	norm := stripQuotes(strings.NewReplacer(`$"`, "", "$'", "").Replace(src))
	norm = strings.ReplaceAll(norm, "\t", " ")
	for strings.Contains(norm, "  ") {
		norm = strings.ReplaceAll(norm, "  ", " ")
	}
	for range 8 {
		m := commandRm.Find(c.loc, norm)
		if m == nil {
			break
		}
		norm = strings.Replace(norm, m[0], "rm", 1)
	}
	if pats.short.Match(c.loc, norm) || pats.dollar.Match(c.loc, norm) {
		deny("recursive rm (quote/escape-normalised)")
	}
	long = pats.long.Match(c.loc, norm)
	if c.findDelete(norm) || c.findDelete(src) {
		deny("recursive delete (find -delete)")
	}
	if !plain && (findRm.Match(c.loc, norm) || findRm.Match(c.loc, src)) {
		deny("mass delete (find/fd running rm)")
	}
	if _, tail, ok := strings.Cut(norm, "xargs"); ok && strings.Contains(tail, "rm") &&
		(xargsRm.Match(c.loc, norm) || xargsRm.Match(c.loc, src)) {
		deny("mass delete (xargs rm)")
	}
	return long
}

func (c *check) findDelete(s string) bool {
	const option = "-delete"
	last := func(before string) bool {
		r, _ := utf8.DecodeLastRuneInString(before)
		return before != "" && c.loc.IsSpace(r)
	}
	if before, ok := strings.CutSuffix(s, option); ok && last(before) {
		return findVerb.Match(c.loc, before)
	}
	for end := len(s); ; {
		at := strings.LastIndex(s[:end], option)
		if at < 0 {
			return false
		}
		before, after := s[:at], s[at+len(option):]
		r, _ := utf8.DecodeRuneInString(after)
		if after != "" && !c.loc.IsAlnum(r) && r != '_' && r != '-' && last(before) {
			_, n := utf8.DecodeLastRuneInString(before)
			return findVerb.Match(c.loc, before[:len(before)-n]+" ")
		}
		end = at + len(option) - 1
	}
}

func (c *check) carriedClean(s string, loneCR bool) bool {
	s = strings.ReplaceAll(s, "<<<", "")
	s = strings.ReplaceAll(s, "<@@", "")
	if strings.Contains(s, "<<") || strings.Contains(s, "@@") || strings.Contains(s, "`") {
		return false
	}
	if !strings.ContainsAny(s, `'"$`) {
		return true
	}
	if loneCR {
		return false
	}
	chars := []rune(s)
	at := func(i int) rune {
		if i < len(chars) {
			return chars[i]
		}
		return 0
	}
	state, prev := 'N', '\n'
	for i := 0; i < len(chars); i++ {
		r := chars[i]
		switch state {
		case 'N':
			switch r {
			case '\\':
				if at(i+1) == '\n' {
					r = prev
				}
				i++
			case '\'':
				if prev == '$' {
					return false
				}
				state = 'S'
			case '"':
				state = 'D'
			case '$':
				end, ok := expansionEnd(chars, i)
				if !ok {
					return false
				}
				if end > i {
					i, r = end, chars[end]
				}
			case '#':
				if c.loc.IsSpace(prev) || strings.ContainsRune(";&|(", prev) {
					state = 'C'
				} else if strings.ContainsRune("<>)", prev) {
					return false
				}
			}
		case 'S':
			if r == '\'' {
				state = 'N'
			}
		case 'D':
			switch r {
			case '\\':
				i++
			case '"':
				state = 'N'
			case '$':
				if n := at(i + 1); n == '(' || n == '{' || n == '[' {
					return false
				}
			}
		case 'C':
			if r == '\n' {
				state = 'N'
			}
		}
		prev = r
	}
	return state == 'N'
}

func expansionEnd(chars []rune, i int) (int, bool) {
	if i+1 >= len(chars) {
		return i, true
	}
	opens := chars[i+1]
	var closes rune
	switch opens {
	case '{':
		closes = '}'
	case '[':
		closes = ']'
	case '(':
		if i+2 >= len(chars) || chars[i+2] != '(' {
			return i, true
		}
		closes = ')'
	default:
		return i, true
	}
	depth := 0
	for i++; i < len(chars); i++ {
		switch r := chars[i]; r {
		case opens:
			depth++
		case closes:
			depth--
			if depth == 0 {
				return i, true
			}
		case '\'', '"', '\\', '$', '`', '#', '\n':
			return 0, false
		}
	}
	return 0, false
}

func (c *check) withoutBodies() string {
	raw := strings.TrimRight(strings.ReplaceAll(lower(c.cmd), "\r", "\n"), "\n")
	loneCR := strings.Contains(strings.ReplaceAll(c.cmd, "\r\n", ""), "\r")
	head, carried := c.stripBodies(raw, true, loneCR)
	if !carried {
		return head
	}
	rest, _ := c.stripBodies(raw, false, loneCR)
	return head + "\n;\n" + rest
}

func (c *check) stripBodies(raw string, checkCarried, loneCR bool) (out string, carried bool) {
	for range maxHeredocs {
		if !strings.Contains(raw, "<<") {
			break
		}
		m := openSingle.Find(c.loc, raw)
		if m == nil {
			m = openDouble.Find(c.loc, raw)
		}
		if m == nil {
			break
		}
		prefix, tail, _ := strings.Cut(raw, m[0])
		masked := prefix + "@@" + m[0][2:] + tail
		if strings.HasSuffix(prefix, "<") {
			raw = masked
			continue
		}
		line := prefix[strings.LastIndexByte(prefix, '\n')+1:]
		inside := strings.Count(line, "'")%2 == 1 || strings.Count(line, `"`)%2 == 1 || strings.Contains(line, "#")
		if !inside && checkCarried && !c.carriedClean(prefix, loneCR) {
			inside, carried = true, true
		}
		if inside {
			raw = masked
			continue
		}
		tail, ok := c.joinOpenerLine(tail)
		if !ok {
			break
		}
		openerLine, body, ok := strings.Cut(tail, "\n")
		if !ok {
			break
		}
		tabs := ""
		if m[1] != "" {
			tabs = "\t*"
		}
		end := shell.NewERE("(^|\n)"+tabs+m[2]+"($|\n)").Find(c.loc, body)
		if end == nil {
			break
		}
		_, after, _ := strings.Cut(body, end[0])
		raw = prefix + " " + openerLine + "\n" + after
	}
	return raw, carried
}

func (c *check) joinOpenerLine(tail string) (string, bool) {
	for {
		line, rest, ok := strings.Cut(tail, "\n")
		if !ok || (len(line)-len(strings.TrimRight(line, `\`)))%2 == 0 {
			return tail, true
		}
		if strings.ContainsAny(line, "#'\"`") || strings.Contains(c.cmd, "\\\r") {
			return "", false
		}
		tail = line[:len(line)-1] + rest
	}
}
