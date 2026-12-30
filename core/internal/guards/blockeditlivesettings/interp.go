package blockeditlivesettings

import (
	"strings"

	"himmel/core/internal/shell"
)

const pyModules = `(json|os|sys|re|pathlib|collections|itertools|datetime)`

const pyWords = ` import as with for in if else elif not and or is none true false try except finally pass
 print len sorted sum min max any all list dict set tuple str int float bool range enumerate zip reversed isinstance open
 json pathlib collections itertools datetime path load loads dumps get keys values items read read_text readlines splitlines
 strip rstrip lstrip find split join startswith endswith lower upper expanduser home joinpath exists isfile isdir basename dirname format append sort index count
 d data f k v x i j n e s t p h cfg conf config settings hooks line lines text name names key val value result item
 w watch hits hit sys stdin argv out rows row res ok pr prs `

var pyKnown = func() map[string]bool {
	known := map[string]bool{}
	for _, w := range strings.Fields(pyWords) {
		known[w] = true
	}
	return known
}()

func (g *guard) writeAPI(s string) bool {
	defer g.plain()()
	return g.match(writeAPIRE, s)
}

func (g *guard) dynamicAPI(s string) bool {
	defer g.plain()()
	return g.match(dynamicAPIRE, s)
}

func (g *guard) homeAndWrite(text string) bool {
	defer g.plain()()
	text = strings.ReplaceAll(text, "\\\r\n", "")
	text = strings.ReplaceAll(text, "\\\n", "")
	if !g.match(interpreterRE, text) || !g.match(homeAPIRE, text) || !g.writeAPI(text) {
		return false
	}
	blanked, ok := g.blankLiterals(text)
	return !ok || g.match(homeAPIRE, blanked)
}

func (g *guard) blankLiterals(text string) (string, bool) {
	if !g.tok || g.dynamicAPI(text) {
		return "", false
	}
	var out strings.Builder
	for k := 0; k < len(g.w); k++ {
		w := g.w[k]
		name := base(w.low)
		if !g.match(interpreterWordRE, name) {
			out.WriteString(" " + w.low)
			continue
		}
		b := k + 2
		if strings.HasPrefix(name, "perl") || strings.HasPrefix(name, "ruby") || b >= len(g.w) || g.w[b].Segment != w.Segment {
			return "", false
		}
		option, body := g.w[k+1], g.w[b]
		if !oneOf(option.low, "-c", "-e", "-p", "--eval", "--print") || body.Expands || body.Globs || body.Redirect+option.Redirect != "" {
			return "", false
		}
		blanked, ok := blankBody(body.low)
		if !ok {
			return "", false
		}
		out.WriteString(" " + w.low + " " + option.low + " " + blanked)
		k = b
	}
	return out.String(), true
}

func blankBody(s string) (string, bool) {
	if strings.Contains(s, "'''") || strings.Contains(s, `"""`) || anyOf(s, "`\\") {
		return "", false
	}
	var out strings.Builder
	quote, previous, start, closed := byte(0), byte(0), 0, false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if quote != 0 {
			if c != quote {
				if c == '\n' || c == '\r' {
					return "", false
				}
				continue
			}
			literal := s[start:i]
			if literal != "home" && !anyOf(literal, "$@{") {
				literal = strings.Repeat(" ", len(literal))
			}
			out.WriteString(string(quote) + literal + string(quote))
			quote, closed, previous = 0, true, c
			continue
		}
		if in(c, " \t\n\r") {
			out.WriteByte(c)
			continue
		}
		if in(c, "#/%?") {
			return "", false
		}
		if closed {
			if !in(c, ")]},;:+.") {
				return "", false
			}
			closed = false
		}
		if c == '\'' || c == '"' {
			if previous != 0 && !in(previous, "([{,=:+;") {
				return "", false
			}
			quote, start = c, i+1
			continue
		}
		out.WriteByte(c)
		previous = c
	}
	return out.String(), quote == 0
}

type pyScratch string

func (g *guard) pythonReads(c string) bool {
	body, ok := g.pythonBody(c)
	return ok && g.pythonBodyReads(body, false, "")
}

func (g *guard) isPlainFolder(p string) bool {
	if !g.isDir(p) {
		return false
	}
	p = strings.TrimPrefix(p, "/")
	path := ""
	for p != "" {
		var part string
		part, p, _ = strings.Cut(p, "/")
		path += "/" + part
		if g.isLink(path) {
			return false
		}
	}
	return true
}

func (g *guard) pythonWritesScratch(c string) bool {
	var scratch pyScratch
	if m := g.find(pyFolderRE, c); m != nil {
		dir := m[1]
		if rest, ok := strings.CutPrefix(dir, "~/"); ok {
			dir = g.home + "/" + rest
		}
		if !strings.Contains(dir, "..") && !strings.Contains(dir, "/./") && !strings.Contains(dir, "//") && g.only(dir, g.letter, "_./-") && g.home != "" {
			if rest, ok := strings.CutPrefix(dir, g.home+"/himmel_tmp/"); ok {
				if first := g.ch(rest, 0); first != "" && (first == "_" || isDigit(first) || g.letter(first)) && g.isPlainFolder(dir) {
					scratch, c = pyScratch(dir), m[2]
				}
			}
		}
	}
	body, ok := g.pythonBody(c)
	return ok && g.pythonBodyReads(body, true, scratch)
}

func (g *guard) pythonBody(c string) (string, bool) {
	defer g.plain()()
	if g.tool != bash {
		return "", false
	}
	first, rest, ok := strings.Cut(chomp(c), "\n")
	if !ok {
		return "", false
	}
	m := g.find(pyFirstLineRE, first)
	if m == nil {
		return "", false
	}
	end := m[5] + m[6]
	body := ""
	last := rest
	if i := strings.LastIndex(rest, "\n"); i >= 0 {
		body, last = rest[:i], rest[i+1:]
	}
	if last != end || len(body) > 20000 || strings.Contains("\n"+body+"\n", "\n"+end+"\n") {
		return "", false
	}
	return body, true
}

func hasClaude(s string) bool { return strings.Contains(lowerASCII(s), ".claude") }

func inTemp(p string) bool {
	return anyStar(p, "/tmp/*", "/var/tmp/*", "/private/tmp/*", "/private/var/tmp/*")
}

func (g *guard) noStrings(s, with string) string {
	return perLine(s, func(l string) string {
		return pyStringRE.ReplaceAll(g.loc, l, func([]string) string { return with })
	})
}

func (g *guard) pythonBodyReads(body string, mayWrite bool, scratch pyScratch) bool {
	defer g.plain()()
	if g.match(pyNotPlainRE, body) {
		return false
	}
	if mayWrite {
		var ok bool
		if body, ok = g.pythonDropWrites(body, scratch); !ok {
			return false
		}
	}
	low := chomp(lowerASCII(body))
	if g.writeAPI(low) || g.dynamicAPI(low) || g.match(pyExtraRE, low) || g.match(pyAliasRE, low) || g.match(pyDotOpenRE, low) {
		return false
	}
	osName := func(m []string) string { return m[1] + " " + m[3] }
	var lines []string
	for line := range strings.SplitSeq(low, "\n") {
		if g.match(pyImportLineRE, line) {
			continue
		}
		line = pyImportRE.ReplaceAll(g.loc, line, func(m []string) string { return m[1] + " " + m[5] })
		line = pyFromImportRE.ReplaceAll(g.loc, line, func([]string) string { return " " })
		line = pyOSNameRE.ReplaceAll(g.loc, line, osName)
		lines = append(lines, pyOSNameRE.ReplaceAll(g.loc, line, osName))
	}
	b := chomp(strings.Join(lines, "\n"))
	if g.match(pyFromRE, b) || anyOf(b, "\\#`") || strings.Contains(b, "'''") || strings.Contains(b, `"""`) {
		return false
	}
	bare := g.noStrings(b, "0")
	if anyOf(bare, `'"`) || strings.Count(b, "replace") != strings.Count(bare, "replace") {
		return false
	}
	b = perLine(b, func(l string) string {
		return pyTextReplaceRE.ReplaceAll(g.loc, l, func([]string) string { return ".x" })
	})
	rest := b
	for {
		m := g.find(pyOpenRE, rest)
		if m == nil {
			break
		}
		rest = firstMatch(rest, m[0], " ")
	}
	if g.match(pyAnyOpenRE, rest) || g.match(pyBareOpenRE, rest) {
		return false
	}
	bare = g.noStrings(b, "0")
	if anyOf(bare, `'"`) {
		return false
	}
	for _, w := range strings.FieldsFunc(bare, func(r rune) bool { return r != '_' && (r < '0' || r > '9') && (r < 'a' || r > 'z') }) {
		if (w[0] < '0' || w[0] > '9') && !pyKnown[w] {
			return false
		}
	}
	return true
}

func (g *guard) pythonDropWrites(body string, scratch pyScratch) (string, bool) {
	if scratch != "" {
		var ok bool
		if body, ok = g.pythonFillNames(body); !ok {
			return "", false
		}
	}
	for {
		m := g.find(pyWriteOpenRE, body)
		if m == nil {
			break
		}
		path := m[1]
		if first := g.ch(path, 0); scratch != "" && first != "" && (first == "_" || isDigit(first) || g.letter(first)) {
			if strings.Contains(path, "/") || strings.Contains(path, "..") || hasClaude(path) || !g.only(path, g.letter, "_.-") || g.isLink(string(scratch)+"/"+path) {
				return "", false
			}
			body = firstMatch(body, m[0], " x ")
			continue
		}
		if !anyStar(path, "/tmp/*", "/var/tmp/*") || strings.Contains(path, "..") || hasClaude(path) || anyOf(path, `$%{\`) {
			return "", false
		}
		real, ok := g.canon(path)
		if !ok || !inTemp(real) || hasClaude(real) || g.isFenced(real) {
			return "", false
		}
		body = firstMatch(body, m[0], " x ")
	}
	return perLine(body, func(l string) string {
		return pyWriteCallRE.ReplaceAll(g.loc, l, func([]string) string { return ".append(" })
	}), true
}

func (g *guard) pythonFillNames(body string) (string, bool) {
	type variable struct{ name, assigned string }
	var found []variable
	for {
		m := g.find(pyVarOpenRE, body)
		if m == nil {
			break
		}
		assign := shell.NewERE("(^|\n|;)[[:space:]]*" + m[1] + `[[:space:]]*=[[:space:]]*['"]([A-Za-z0-9_][A-Za-z0-9_.-]*)['"][[:space:]]*(` + "\n|;|$)")
		a := g.find(assign, body)
		if a == nil {
			return "", false
		}
		found = append(found, variable{m[1], a[0]})
		body = firstMatch(body, m[0], "open('"+a[2]+"','w')")
	}
	for _, v := range found {
		rest := firstMatch(body, v.assigned, " ")
		read := shell.NewERE(`open[[:space:]]*\([[:space:]]*` + v.name + `[[:space:]]*(,[^()]*)?\)`)
		for {
			m := g.find(read, rest)
			if m == nil {
				break
			}
			rest = firstMatch(rest, m[0], " x ")
		}
		if g.match(shell.NewERE(`(^|[^A-Za-z0-9_])`+v.name+`([^A-Za-z0-9_]|$)`), g.noStrings(rest, "S")) {
			return "", false
		}
	}
	return body, true
}

func firstFields(s string, n int) string {
	var out []string
	for line := range strings.SplitSeq(s, "\n") {
		field := ""
		if list := words(line); len(list) >= n {
			field = list[n-1]
		}
		out = append(out, field)
	}
	return chomp(strings.Join(out, "\n"))
}

func (g *guard) readsByText(c string) bool {
	if anyOf(c, ";&|`>") || strings.Contains(c, "$(") || strings.Contains(c, "<(") {
		return false
	}
	tee := teeRE
	if g.tool == bash {
		tee = teeBashRE
	}
	if g.match(tee, c) {
		return false
	}
	switch firstFields(c, 1) {
	case "rg":
		return !anyOf(c, "$*?[{") && !g.match(rgPreRE, drop(c, `'"\`))
	case "cat", "head", "tail", "grep", "diff", "wc", "ls":
		return true
	case "less":
		return !strings.Contains(c, " -o") && !strings.Contains(c, "--log-file")
	case "jq":
		return !strings.Contains(c, " -i") && !strings.Contains(c, "--in-place")
	case "git":
		return oneOf(firstFields(c, 2), "diff", "show", "log", "status", "blame") && !strings.Contains(c, "--output")
	}
	return false
}

func (g *guard) plainANSIWords(c string) bool {
	defer g.plain()()
	rest := c
	for _, escape := range []string{`\t`, `\n`, `\r`} {
		rest = strings.ReplaceAll(rest, escape, "")
	}
	if strings.Contains(rest, `\`) {
		return false
	}
	seen := false
	for _, w := range words(c) {
		if !strings.Contains(w, "$'") {
			continue
		}
		seen = true
		if w = g.lower(drop(w, `"'$`)); strings.Contains(w, "settings") || strings.Contains(w, "claude") {
			return false
		}
	}
	return seen
}

func ansiInBraces(s string) bool {
	depth, parameter := 0, false
	for i := 0; i < len(s); i++ {
		inside := depth > 0 && parameter
		switch s[i] {
		case '$':
			switch at(s, i+1) {
			case '{':
				parameter = true
			case '\'':
				if inside {
					return true
				}
			}
		case '{':
			depth++
		case '}':
			depth = max(depth-1, 0)
		case '\\', '"', '\'', '`':
			if inside {
				return true
			}
		}
	}
	return false
}
