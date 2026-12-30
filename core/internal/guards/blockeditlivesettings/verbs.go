package blockeditlivesettings

import (
	"slices"
	"strings"

	"himmel/core/internal/shell"
)

var (
	segmentBreaks   = strings.NewReplacer(";", "\n", "&", "\n", "|", "\n")
	segmentBreaksPS = strings.NewReplacer(";", "\n", "&", "\n", "|", "\n", "#", "\n")
)

func (g *guard) takesValue(wrapper, option string) bool {
	if len(option) > 2 && option[0] == '-' && option[1] != '-' {
		for i := 1; i < len(option); i++ {
			if g.takesValue(wrapper, "-"+option[i:i+1]) {
				return i == len(option)-1
			}
		}
		return false
	}
	if wrapper == "env" && len(option) > 2 && strings.HasPrefix(option, "--") {
		if strings.Contains(option, "=") {
			return false
		}
		full, count := "", 0
		for _, name := range envOptions {
			if name == option[2:] {
				full, count = name, 1
				break
			}
			if strings.HasPrefix(name, option[2:]) {
				full = name
				count++
			}
		}
		return count == 1 && oneOf(full, "unset", "chdir", "split-string", "argv0")
	}
	return slices.Contains(valueOptions[wrapper], option)
}

type wrapping struct {
	state     int
	name      string
	operands  int
	skipsNext bool
}

func (w *wrapping) open(name string) {
	w.state, w.name, w.operands = 1, name, 0
	if name == "timeout" || name == "taskset" {
		w.operands = 1
	}
}

func (w *wrapping) operand(word string) {
	if w.skipsNext {
		return
	}
	if !strings.HasPrefix(word, "-") && w.operands > 0 {
		w.operands--
		w.skipsNext = true
	}
	if word != "" && isDigit(word[:1]) {
		w.skipsNext = true
	}
}

func (g *guard) wrapperOption(w *wrapping, option string) {
	if w.name == "taskset" && (strings.HasPrefix(option, "--cpu-list") || strings.HasPrefix(option, "-c") || g.shortOption(option, "c")) {
		w.operands = 0
	}
	if g.takesValue(w.name, option) {
		w.skipsNext = true
	}
}

func isUnjudged(word string, expands, globs bool) bool {
	switch {
	case oneOf(word, "[", "[[", "test"):
		return false
	case expands || globs || strings.HasPrefix(word, "-"):
		return true
	case !strings.Contains(word, "/"):
		return false
	}
	return !oneOf(shortDir(word), "/bin", "/usr/bin", "/usr/local/bin", "/opt/homebrew/bin") ||
		!oneOf(base(word), "cat", "head", "tail", "grep", "rg", "diff", "wc", "ls", "less", "jq", "git")
}

func (g *guard) isFolderItself(low string) bool {
	if !g.mentionsFolder(low) {
		return false
	}
	if g.climbs(low) {
		return true
	}
	rest := low
	if i := strings.LastIndex(low, ".claude"); i >= 0 {
		rest = low[i+len(".claude"):]
	}
	return strings.Trim(rest, "/.") == "" || rest[0] != '/' || anyOf(rest, "*?[{$`(")
}

func (g *guard) destination(word, low string) bool {
	g.dests = append(g.dests, word)
	return g.isFolderItself(low)
}

func afterT(s string) (string, bool) {
	if strings.HasPrefix(s, "-") {
		if i := strings.IndexByte(s, 't'); i > 0 {
			return s[i+1:], true
		}
	}
	return s, false
}

func (g *guard) operandDestination(word, low string) bool {
	switch {
	case star("-*=*", low):
		return g.destination(after(word, "="), after(low, "="))
	case strings.HasPrefix(low, "--"):
	case strings.HasPrefix(low, "-"):
		if rest, ok := afterT(low); ok && rest != "" {
			word, _ = afterT(word)
			return g.destination(word, rest)
		}
	default:
		return g.destination(word, low)
	}
	return false
}

func (g *guard) wordDestinations(k int, subshell bool) bool {
	if subshell && g.destsDone {
		return false
	}
	segment, hit := g.w[k].Segment, false
	first := k
	for first > 0 && g.w[first-1].Segment == segment {
		first--
	}
	for i := first; i < len(g.w); i++ {
		w := g.w[i]
		if !subshell && w.Segment > segment {
			break
		}
		got := false
		switch {
		case w.Redirect != "":
			got = strings.Contains(w.Redirect, ">") && g.destination(w.Text, w.low)
		case i <= k:
		case subshell:
			got = g.destination(w.Text, w.low)
		default:
			got = g.operandDestination(w.Text, w.low)
		}
		hit = hit || got
	}
	g.destsDone = g.destsDone || subshell
	return hit
}

func (g *guard) textDestinations(skip int, all bool, low, norm string) bool {
	lows, list := words(low), words(norm)
	if len(list) != len(lows) {
		list = lows
	}
	next, hit := false, false
	add := func(got bool) { hit = hit || got }
	redirect := func(i int) {
		if rest := lows[i][strings.LastIndex(lows[i], ">")+1:]; rest == "" {
			next = true
		} else {
			add(g.destination(list[i][strings.LastIndex(list[i], ">")+1:], rest))
		}
	}
	for i, w := range lows {
		redirects := strings.Contains(w, ">")
		switch {
		case next:
			next = false
			add(g.destination(list[i], w))
			if all && redirects {
				redirect(i)
			}
		case redirects:
			redirect(i)
		case i < skip:
		case all:
			add(g.destination(list[i], w))
		default:
			add(g.operandDestination(list[i], w))
		}
	}
	return hit
}

func (g *guard) runsUnjudged(low, norm string) bool {
	g.dests, g.destsDone = nil, false
	if !g.tok {
		return g.runsUnjudgedText(low, norm)
	}
	segment, done := -1, false
	var wrap wrapping
	for k, w := range g.w {
		if w.Segment != segment {
			segment, done = w.Segment, false
			wrap = wrapping{name: wrap.name}
		}
		if done || w.Redirect != "" || w.Assignment {
			continue
		}
		if wrap.state != 0 {
			wrap.operand(w.low)
		}
		if wrap.skipsNext {
			wrap.skipsNext = false
			if !isUnjudged(w.Text, w.Expands, w.Globs) {
				continue
			}
		}
		switch {
		case wrap.state == 0 && !w.Quoted && oneOf(w.low, "if", "then", "else", "elif", "do", "while", "until", "!", "{"):
			continue
		case wrap.state == 1 && w.low == "--":
			wrap.state = 2
			continue
		case wrap.state == 1 && strings.HasPrefix(w.low, "-"):
			g.wrapperOption(&wrap, w.low)
			continue
		case wrap.state != 0 && g.lowerAssign(w.low):
			continue
		}
		done = true
		subshell := g.seps[w.Segment] == "("
		if isUnjudged(w.Text, w.Expands, w.Globs || subshell) {
			if g.wordDestinations(k, subshell) {
				return true
			}
		} else if slices.Contains(wrappers, w.low) {
			wrap.open(w.low)
			done = false
		}
	}
	return false
}

func (g *guard) runsUnjudgedText(low, norm string) bool {
	if norm == "" {
		norm = low
	}
	pieces := strings.Split(chomp(segmentBreaks.Replace(low)), "\n")
	written := strings.Split(chomp(segmentBreaks.Replace(norm)), "\n")
	same := len(pieces) == len(written)
	at := func(i int) string {
		if i < len(written) {
			return written[i]
		}
		return ""
	}
	wholeDone := false
	var wrap wrapping
	for i, piece := range pieces {
		list := words(piece)
		n := 0
		wrap = wrapping{name: wrap.name}
	command:
		for ; n < len(list); n++ {
			w := list[n]
			if wrap.state != 0 {
				wrap.operand(w)
			}
			if wrap.skipsNext {
				wrap.skipsNext = false
				if !isUnjudged(w, strings.Contains(w, "$"), anyOf(w, "*?[{(")) {
					continue
				}
			}
			switch {
			case oneOf(w, "if", "then", "else", "elif", "do", "while", "until", "!", "{", "("):
			case g.lowerAssign(w):
			case wrap.state == 1 && w == "--":
				wrap.state = 2
			case wrap.state == 1 && strings.HasPrefix(w, "-"):
				g.wrapperOption(&wrap, g.lower(w))
			case slices.Contains(wrappers, w):
				wrap.open(w)
			default:
				break command
			}
		}
		word := "-"
		if n < len(list) {
			word = list[n]
			if exact := words(at(i)); same && len(exact) == len(list) {
				word = exact[n]
			}
		}
		if oneOf(word, "-", "--", "*", "+") || !isUnjudged(word, strings.Contains(word, "$"), anyOf(word, "*?[{(") || g.flip) {
			continue
		}
		all := g.flip || strings.Contains(word, "(")
		text, exact := piece, at(i)
		if all {
			if wholeDone {
				continue
			}
			wholeDone = true
			for k := i + 1; k < len(pieces); k++ {
				text += " " + pieces[k]
				exact += " " + at(k)
			}
		}
		if !same {
			exact = text
		}
		if g.textDestinations(n+1, all, text, exact) {
			return true
		}
	}
	return false
}

func (g *guard) segmentTexts() []string {
	texts := make([]string, len(g.seps))
	for _, w := range g.w {
		texts[w.Segment] += " " + w.low
	}
	return texts
}

func (g *guard) verbWrites(kind string, p *shell.ERE) bool {
	if !g.tok {
		return true
	}
	texts := g.segmentTexts()
	matched, found := map[int]bool{}, map[int]bool{}
	for s, text := range texts {
		if g.match(p, text) {
			matched[s] = true
			if kind == "checkout" && g.match(gitWordRE, text) && !g.gitReads(s) {
				return true
			}
		}
	}
	if len(matched) == 0 {
		return true
	}
	if kind == "checkout" {
		return false
	}
	for k, w := range g.w {
		if !matched[w.Segment] || w.Redirect != "" {
			continue
		}
		name := base(w.low)
		if !(kind == "tar" && oneOf(name, "tar", "gtar", "bsdtar") || kind == "unzip" && name == "unzip") {
			continue
		}
		found[w.Segment] = true
		j := k + 1
		for j < len(g.w) && g.w[j].Segment == w.Segment && g.w[j].Redirect != "" {
			j++
		}
		if j >= len(g.w) || g.w[j].Segment != w.Segment {
			return true
		}
		reads := []string{"-c*", "-t*", "--create", "--list", "c*", "t*"}
		if kind == "unzip" {
			reads = []string{"-l*", "-t*", "-v*"}
		}
		if !anyStar(g.w[j].Text, reads...) {
			return true
		}
	}
	for s := range matched {
		if !found[s] {
			return true
		}
	}
	return false
}

func (g *guard) gitReads(segment int) bool {
	seen, state := 0, 0
	for _, w := range g.w {
		if w.Segment != segment || w.Redirect != "" {
			continue
		}
		if !w.plain() || strings.HasPrefix(w.low, "--output") {
			return false
		}
		if base(w.low) == "git" {
			seen++
		}
		switch state {
		case 0:
			if w.low != "git" {
				return false
			}
			state = 1
		case 1:
			switch w.Text {
			case "-C":
				state = 2
			case "diff", "show", "log", "status", "blame", "grep":
				state = 3
			default:
				return false
			}
		case 2:
			state = 1
		}
	}
	return state == 3 && seen == 1
}

func (g *guard) linkWrites() bool {
	if !g.tok {
		return true
	}
	hit := false
	for _, w := range g.w {
		if g.match(linkVerbRE, w.low) {
			hit = true
			if !g.match(dashWordRE, w.low) || !w.plain() || w.Redirect != "" {
				return true
			}
		}
	}
	return !hit
}

func (g *guard) partWrites() bool {
	if !g.tok {
		return true
	}
	hit := false
	for _, w := range g.w {
		if !g.match(writeVerbRE, w.low) {
			continue
		}
		hit = true
		if !w.plain() || w.Redirect != "" || strings.Contains(w.low, "=") {
			return true
		}
		for part := range strings.SplitSeq(before(w.low, "\n"), "/") {
			if oneOf(part, "cp", "mv", "install", "rsync", "dd", "tee", "truncate") {
				return true
			}
		}
	}
	return !hit
}

func (g *guard) githubWrites() bool {
	if !g.tok {
		return true
	}
	expands := map[int]bool{}
	for _, w := range g.w {
		expands[w.Segment] = expands[w.Segment] || w.Expands
	}
	for s, text := range g.segmentTexts() {
		if g.match(ghWordRE, text) && (expands[s] || g.match(ghWriteRE, text)) {
			return true
		}
	}
	return false
}

func (g *guard) verbSegment(s string, p *shell.ERE) string {
	for line := range strings.SplitSeq(segmentBreaksPS.Replace(s), "\n") {
		if line != "" && g.match(p, line) {
			return line
		}
	}
	return s
}

func (g *guard) hasWriteVerb(low, norm string) bool {
	isBash := g.tool == bash
	if g.matchLine(writeVerbRE, low) && (!isBash || g.partWrites()) {
		return true
	}
	if g.matchLine(linkVerbRE, low) && (!isBash || g.linkWrites()) {
		return true
	}
	if g.match(ghWordRE, low) && (isBash && g.githubWrites() || !isBash && g.match(ghWriteRE, low)) {
		g.ghWrite = true
		return true
	}
	if g.matchLine(tarVerbRE, low) {
		if isBash {
			if g.verbWrites("tar", tarVerbRE) {
				return true
			}
		} else if s := g.verbSegment(norm, tarAnyCaseRE); !anyStar(s, "* -c*", "*--create*", "* -t*", "*--list*",
			"* tar c*", "* tar t*", "* gtar c*", "* gtar t*", "* bsdtar c*", "* bsdtar t*",
			"tar c*", "tar t*", "gtar c*", "gtar t*", "bsdtar c*", "bsdtar t*") {
			return true
		}
	}
	if g.matchLine(unzipVerbRE, low) {
		if isBash {
			if g.verbWrites("unzip", unzipVerbRE) {
				return true
			}
		} else if s := g.verbSegment(low, unzipVerbRE); !anyStar(s, "* unzip -l*", "* unzip -t*", "* unzip -v*", "unzip -l*", "unzip -t*", "unzip -v*") {
			return true
		}
	}
	if g.matchLine(checkoutVerbRE, low) {
		if isBash {
			if g.verbWrites("checkout", checkoutVerbRE) {
				return true
			}
		} else if g.matchLine(gitWordRE, g.verbSegment(low, checkoutVerbRE)) {
			return true
		}
	}
	return isBash && g.runsUnjudged(low, norm)
}
