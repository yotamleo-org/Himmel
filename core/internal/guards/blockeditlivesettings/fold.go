package blockeditlivesettings

import (
	"runtime"
	"slices"
	"strings"
)

const claudeFolder = ".claude"

type folding struct {
	expandOnly bool
	unquoted   bool
	main       bool
	extended   bool
}

func (g *guard) runes(s string) []rune {
	if g.loc.UTF8 {
		return []rune(s)
	}
	out := make([]rune, len(s))
	for i := range len(s) {
		out[i] = rune(s[i])
	}
	return out
}

func indexFrom(s []rune, i int, c rune) int {
	for i < len(s) && s[i] != c {
		i++
	}
	return i
}

func skipPair(s []rune, i int, open, end rune) int {
	for depth := 0; i < len(s); i++ {
		if s[i] == open {
			depth++
		} else if s[i] == end {
			if depth--; depth == 0 {
				break
			}
		}
	}
	return i + 1
}

func (g *guard) canBeClaude(text string, f folding) bool {
	if f.expandOnly && !strings.Contains(text, "$") || !anyOf(text, "*?[{$(#^~`") {
		return false
	}
	c := g.runes(text)
	n := len(c)
	get := func(i int) rune {
		if i >= 0 && i < n {
			return c[i]
		}
		return 0
	}
	type brace struct {
		at    int
		comma bool
	}
	var (
		pat    []rune
		braces []brace
		groups []int
	)
	add := func(s string) { pat = append(pat, []rune(s)...) }
	last := -1
scan:
	for i := 0; i < n; {
		ch := c[i]
		i++
		start := len(pat)
		if f.expandOnly && strings.ContainsRune("{},*?[]()|#^~", ch) {
			pat = append(pat, '\\', ch)
			continue
		}
		switch ch {
		case '{':
			braces = append(braces, brace{at: len(pat)})
			add("@(")
		case '}':
			if len(braces) == 0 {
				add("}")
				break
			}
			b := braces[len(braces)-1]
			braces = braces[:len(braces)-1]
			start = b.at
			if b.comma {
				add(")")
				break
			}
			inner := string(pat[b.at+2:])
			pat = pat[:b.at]
			if strings.Contains(inner, "..") {
				add("*")
			} else {
				add("{" + inner + "}")
			}
		case '[':
			j := i
			if get(j) == '!' || get(j) == '^' {
				j++
			}
			if get(j) == ']' {
				j++
			}
			for ; j < n && c[j] != ']'; j++ {
				if kind := get(j + 1); c[j] == '[' && (kind == ':' || kind == '.' || kind == '=') {
					for j += 2; j < n && (c[j] != kind || get(j+1) != ']'); j++ {
					}
					j++
				}
			}
			if j >= n {
				add(`\[`)
				break
			}
			if slices.Contains(c[i:j], '$') {
				add("?")
			} else {
				pat = append(append(pat, '['), c[i:j+1]...)
			}
			i = j + 1
		case '(':
			if get(i) == '#' {
				return true
			}
			groups = append(groups, start)
			if before := get(i - 2); f.extended && before != 0 && strings.ContainsRune("@*?+!", before) {
				add("(")
			} else {
				add("@(")
			}
		case ')':
			if len(groups) == 0 {
				add(`\)`)
				break
			}
			add(")")
			start = groups[len(groups)-1]
			groups = groups[:len(groups)-1]
		case '|':
			if len(groups) > 0 {
				add("|")
			} else {
				add(`\|`)
			}
		case '#':
			if last >= 0 && get(i-2) != '(' {
				pat = pat[:last]
			}
			add("*")
			start = last
		case '^', '~':
			if len(groups) == 0 {
				add("*")
				if len(braces) == 0 {
					break scan
				}
				break
			}
			start = groups[len(groups)-1]
			groups = groups[:len(groups)-1]
			pat = pat[:start]
			add("*")
			for depth := 0; i < n; i++ {
				if c[i] == '(' {
					depth++
				} else if c[i] == ')' {
					if depth == 0 {
						break
					}
					depth--
				}
			}
			i++
		case '`':
			i = indexFrom(c, i, '`') + 1
			add("*")
		case ',':
			if len(braces) > 0 {
				add("|")
				braces[len(braces)-1].comma = true
			} else {
				add(",")
			}
		case '$':
			next := string(get(i))
			switch {
			case i >= n:
				add("$")
				continue
			case next == "{":
				i = skipPair(c, i, '{', '}')
			case next == "(":
				i = skipPair(c, i, '(', ')')
			case next == "_" || g.letter(next):
				for i < n && (c[i] == '_' || isDigit(string(c[i])) || g.letter(string(c[i]))) {
					i++
				}
			default:
				i++
			}
			add("*")
		default:
			pat = append(pat, ch)
		}
		last = start
	}
	pattern := string(pat)
	if len(braces) > 0 {
		rest := strings.ReplaceAll(string(pat[braces[0].at:]), "@(", "{")
		pattern = string(pat[:braces[0].at]) + strings.ReplaceAll(rest, "|", ",")
	}
	pattern += strings.Repeat(")", len(groups))
	if (globber{fold: true, extended: true}).match(pattern, claudeFolder) {
		return true
	}
	if f.expandOnly {
		return false
	}
	if !f.extended && hasExtendedGroup(text) {
		extended := f
		extended.extended = true
		if g.canBeClaude(text, extended) {
			return true
		}
	}
	if open := strings.LastIndexByte(text, '('); open > 0 && strings.HasSuffix(text, ")") {
		text = text[:open]
		return lowerASCII(text) == claudeFolder || g.canBeClaude(text, f)
	}
	return false
}

func hasExtendedGroup(s string) bool {
	for i := 1; i < len(s); i++ {
		if s[i] == '(' && in(s[i-1], "@*?+!") {
			return true
		}
	}
	return false
}

func (g *guard) foldNames(s string, f folding) string {
	if g.size(s) <= 2048 || strings.Contains(s, "\x1f") {
		out, kept := g.foldPart(s, f)
		return out + kept
	}
	list := strings.Split(s, " ")
	firstTick, lastTick := len(list), -1
	for i, w := range list {
		if strings.Contains(w, "`") {
			firstTick, lastTick = min(firstTick, i), i
		}
	}
	var out, kept, part strings.Builder
	size, round, curly := 0, 0, 0
	flush := func() {
		o, k := g.foldPart(part.String(), f)
		out.WriteString(o)
		kept.WriteString(k)
		part.Reset()
		size = 0
	}
	for i, w := range list {
		part.WriteString(w)
		size += g.size(w)
		round, curly = depthAfter(w, round, '(', ')'), depthAfter(w, curly, '{', '}')
		if i == len(list)-1 {
			break
		}
		part.WriteString(" ")
		if size >= 1024 && round == 0 && curly == 0 && (i < firstTick || i >= lastTick) {
			flush()
		} else {
			size++
		}
	}
	flush()
	return out.String() + kept.String()
}

func depthAfter(w string, depth int, open, end byte) int {
	opened, closed := 0, 0
	for i := range len(w) {
		switch {
		case w[i] == open:
			opened++
		case w[i] == end && opened > 0:
			opened--
		case w[i] == end:
			closed++
		}
	}
	return max(depth-closed, 0) + opened
}

func (g *guard) foldPart(t string, f folding) (string, string) {
	pattern, gate := foldRE, foldGateRE
	if f.main {
		pattern, gate = foldMainRE, foldMainGateRE
	}
	if !g.match(gate, t) {
		return t, ""
	}
	var out, kept strings.Builder
	word := ""
	write := func(s string) {
		out.WriteString(s)
		if i := strings.LastIndexFunc(s, func(r rune) bool { return g.loc.IsSpace(r) || strings.ContainsRune("=:<>|;&(`", r) }); i >= 0 {
			word = s[i+len(g.ch(s, i)):]
		} else {
			word += s
		}
	}
	for {
		m := g.find(pattern, t)
		if m == nil {
			break
		}
		lead, name := m[1], m[2]
		x := before(t, m[0])
		t = t[len(x)+len(m[0]):]
		write(x + lead)
		if anyStar(name, ".claude`*", ".claude$(*") {
			t, name = name[len(claudeFolder):]+t, claudeFolder
		}
		if g.mayFold(lead, name, word, f) && g.canBeClaude(name, f) {
			if strings.Contains(name, "/") {
				kept.WriteString("\n" + g.foldNames(name[len(g.ch(name, 0)):], f))
			}
			name = claudeFolder
		} else {
			head := name
			switch {
			case strings.HasPrefix(name, "(") || hasExtendedGroup(name[:min(2, len(name))]) && in(name[0], "@+!"):
				head = before(name, "(") + "("
			case strings.Contains(name, "$(") || strings.Contains(name, "${") || strings.Contains(name, "`"):
				i := strings.IndexAny(name, "$`")
				head = name[:i+1]
				if name[i] == '$' {
					head += g.ch(name, i+1)
				}
			}
			t, name = name[len(head):]+t, head
		}
		write(name)
	}
	return out.String() + t, kept.String()
}

func (g *guard) mayFold(lead, name, word string, f folding) bool {
	if lead == "/" && word != "x" && !(word != "" && in(word[0], "/~$.*")) && !strings.Contains(word, "../") {
		return false
	}
	rest := name
	starts := name != "" && in(name[0], "*?[")
	if !f.unquoted && starts {
		for {
			m := g.find(foldStripRE, rest)
			if m == nil {
				break
			}
			rest = firstMatch(rest, m[0], "")
		}
	}
	if strings.Trim(rest, "*?") == "" && !g.dots {
		return false
	}
	if anyStar(name, "$(*", "${*", "`*") {
		c := g.ch(name[strings.LastIndexAny(name, "`)}")+1:], 0)
		if c == "" || !isDigit(c) && !g.letter(c) && !strings.Contains("._*?[{-", c) {
			return false
		}
	}
	if starts && strings.Contains(name, "/") && !g.dots {
		return false
	}
	joined := lead + ":" + name
	if lead != "/" && (strings.Contains(joined, ":(") || strings.Contains(joined, ":@(") || strings.Contains(joined, ":+(") || strings.Contains(joined, ":!(")) {
		return false
	}
	return !strings.Contains(joined, "-:*") && !strings.Contains(joined, "-:?") && !strings.Contains(joined, "-:[")
}

func (g *guard) unquote(s string) string {
	defer g.plain()()
	var out []byte
	quote, start := byte(0), 0
	for i := 0; i < len(s); {
		c := s[i]
		i++
		if quote == 0 {
			switch c {
			case '\'', '"':
				quote, start = c, i
			case '\\':
				i++
				out = append(out, '*')
			default:
				out = append(out, c)
			}
			continue
		}
		if quote == '"' && c == '\\' {
			i++
			continue
		}
		if c != quote {
			continue
		}
		part := s[start : i-1]
		quote = 0
		joined := string(c) + ":" + part
		switch {
		case joined == `":$home` || joined == `":${home}`:
			out = append(out, "$home"...)
		case len(out) > 0 && !in(out[len(out)-1], " \t\n\v\f\r/=:<>|;&(`"):
			out = append(out, '*')
		case strings.HasSuffix(joined, ":") || strings.Contains(joined, ":.") || strings.HasPrefix(joined, `":$`) || strings.HasPrefix(joined, "\":`"):
			out = append(out, '*')
		default:
			out = append(out, '_')
		}
	}
	if quote != 0 {
		out = append(out, '*')
	}
	return string(out)
}

func (g *guard) receiver(s string) (string, bool) {
	list := words(before(s, "\n"))
	for len(list) > 0 && g.lowerAssign(list[0]) {
		list = list[1:]
	}
	if len(list) == 0 {
		return "", false
	}
	name, next := list[0], ""
	if len(list) > 1 {
		next = list[1]
	}
	if strings.HasPrefix(name, "/bin/") || strings.HasPrefix(name, "/usr/bin/") {
		name = strings.TrimPrefix(strings.TrimPrefix(name, "/usr"), "/bin/")
	}
	switch name {
	case "cat", "tee":
		return name, true
	case "git":
		return name, next == "commit"
	case "gh":
		return name, oneOf(next, "pr", "issue", "release", "api")
	}
	return name, false
}

func pipesDescriptors(s string) bool {
	return strings.Contains(s, ">(") || strings.Contains(s, "/dev/fd/") || star("*/proc/*/fd*", s)
}

func (g *guard) splitBodies(low, written string) (own, bodies string, ok bool) {
	quoted, plain := " ", " "
	rest := written
	for {
		m := g.find(quotedHereRE, rest)
		if m == nil {
			break
		}
		quoted += m[1] + " "
		rest = after(rest, m[0])
	}
	if quoted == " " {
		return "", "", false
	}
	end, continued := "", false
	for line := range strings.SplitSeq(written, "\n") {
		if end != "" {
			if strings.TrimLeft(line, "\t") == end {
				if continued {
					return "", "", false
				}
				end = ""
			}
			continued = strings.HasSuffix(line, `\`)
			continue
		}
		rest = line
		for {
			m := g.find(plainHereRE, rest)
			if m == nil {
				break
			}
			plain += m[1] + " "
			rest = after(rest, m[0])
		}
		continued = false
		if m := g.find(openHereRE, drop(line, `'"\`)); m != nil {
			end = m[2]
		}
	}
	quoted, plain = g.lower(quoted), g.lower(plain)

	var out, data, blank, body strings.Builder
	found, tabs, targets := false, false, ""
	end = ""
	keep := func() {
		if body.Len() > 0 {
			out.WriteString(blank.String())
			data.WriteString(body.String())
			found = true
		}
	}
	for line := range strings.SplitSeq(low, "\n") {
		if end != "" {
			text := line
			if tabs {
				text = strings.TrimLeft(line, "\t")
			}
			if text != end {
				blank.WriteString("\n")
				body.WriteString(line + "\n")
				continue
			}
			keep()
			blank.Reset()
			body.Reset()
			end = ""
			out.WriteString(line + "\n")
			data.WriteString("\n")
			continue
		}
		out.WriteString(line + "\n")
		data.WriteString("\n")
		m := g.find(lastHereRE, line)
		if m == nil {
			continue
		}
		tabs = m[1] != ""
		if !strings.Contains(quoted, " "+m[2]+" ") || strings.Contains(plain, " "+m[2]+" ") {
			continue
		}
		cut := strings.LastIndex(line, "<<")
		segment := line[:cut]
		if strings.Contains(line[cut:], "|") || pipesDescriptors(line) || g.match(hereToDescriptorRE, line) || strings.Contains(segment, "<<") {
			continue
		}
		breakAt := strings.LastIndexAny(segment, ";&|(") + 1
		lead := segment[:breakAt]
		segment = segment[breakAt:]
		name, ok := g.receiver(segment)
		if !ok {
			continue
		}
		if outer, inside := strings.CutSuffix(lead, "$("); inside {
			if name, ok = g.receiver(outer[strings.LastIndexAny(outer, ";&|(")+1:]); !ok || name == "cat" {
				continue
			}
		} else if strings.HasSuffix(lead, "(") {
			continue
		}
		end = m[2]
		rest = line
		for {
			m := g.find(hereTargetRE, rest)
			if m == nil {
				break
			}
			targets += " " + base(m[1])
			rest = after(rest, m[0])
		}
		if name == "tee" {
			for _, w := range words(after(segment, "tee")) {
				if !strings.HasPrefix(w, "-") {
					targets += " " + base(w)
				}
			}
		}
	}
	keep()
	if !found {
		return "", "", false
	}
	own = out.String()
	if g.match(groupPipedRE, own) || g.match(definesRE, own) || pipesDescriptors(own) || g.match(dataRunsRE, own) || g.match(dataDotRE, own) || g.match(redefinesRE, own) {
		return "", "", false
	}
	left := own
	for _, cat := range []string{"$(cat <<", "$(/bin/cat <<", "$(/usr/bin/cat <<"} {
		left = strings.ReplaceAll(left, cat, "")
	}
	if anyOf(left, "$`") || g.match(dataShellRE, own) || g.runsTarget(own, targets) {
		return "", "", false
	}
	return own, data.String(), true
}

func (g *guard) nameChars(s, with string) string {
	var out strings.Builder
	for i := 0; i < len(s); {
		c := g.ch(s, i)
		i += len(c)
		if g.lowerLetter(c) || isDigit(c) || strings.Contains("_.+-", c) {
			out.WriteString(c)
		} else {
			out.WriteString(with)
		}
	}
	return out.String()
}

func (g *guard) runsTarget(own, targets string) bool {
	if targets == "" {
		return false
	}
	spaced := "  " + g.nameChars(own, "  ") + "  "
	list := words(before(targets, "\n"))
	for _, t := range list {
		t = g.nameChars(t, " ")
		t = t[strings.LastIndexByte(t, ' ')+1:]
		if t != "" && strings.Count(spaced, " "+t+" ") >= 2 {
			return true
		}
	}
	for _, w := range words(strings.NewReplacer(";", " ", "&", " ", "|", " ", "<", " ", ">", " ").Replace(own)) {
		if !anyOf(w, "*?[") && !hasExtendedGroup(w) {
			continue
		}
		w = base(w)
		if anyOf(w, "()") {
			return true
		}
		for _, t := range list {
			if (globber{extended: runtime.GOOS != "darwin"}).match(w, base(t)) {
				return true
			}
		}
	}
	return false
}

func pasteLines(a, b string) string {
	left, right := strings.Split(a, "\n"), strings.Split(b, "\n")
	for len(left) < len(right) {
		left = append(left, "")
	}
	for i, line := range right {
		left[i] += line
	}
	return chomp(strings.Join(left, "\n"))
}

func (g *guard) settingsNames(leaf string, globs bool) []string {
	if !anyOf(leaf, "*?[{~:()") && !strings.HasSuffix(leaf, ".") && !strings.HasSuffix(leaf, " ") {
		return nil
	}
	const file, local = "settings.json", "settings.local.json"
	short := func(s string) bool {
		s = g.fold(s)
		return len(s) > 7 && strings.HasPrefix(s, "settin~") && isDigit(s[7:8]) && strings.HasSuffix(s[8:], ".jso")
	}
	var out []string
	plain := strings.TrimRight(before(leaf, ":"), ". ")
	switch {
	case plain == leaf && short(leaf) || plain != leaf && short(plain):
		out = []string{file, local}
	case plain == leaf:
	case g.fold(plain) == file:
		out = []string{file}
	case g.fold(plain) == local:
		out = []string{local}
	}
	if !globs {
		return out
	}
	pat := leaf
	for {
		head, rest, ok := strings.Cut(pat, "(")
		if !ok {
			break
		}
		if head != "" && in(head[len(head)-1], "@+!?*") {
			head = head[:len(head)-1]
		}
		pat = head + "*" + rest[strings.LastIndexByte(rest, ')')+1:]
	}
	pat = strings.ReplaceAll(pat, ")", "*")
	for {
		head, rest, ok := strings.Cut(pat, "{")
		if !ok {
			break
		}
		pat = head + "*" + after(rest, "}")
	}
	pat = strings.ReplaceAll(pat, "}", "*")
	if strings.Trim(pat, "*") == "" && !hasExtendedGroup(leaf) || !anyOf(pat, "*?[") {
		return out
	}
	for _, name := range []string{file, local} {
		if (globber{fold: true, extended: runtime.GOOS != "darwin"}).match(pat, name) && !slices.Contains(out, name) {
			out = append(out, name)
		}
	}
	return out
}
