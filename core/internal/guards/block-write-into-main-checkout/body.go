package maincheckout

import (
	"regexp"
	"strings"
)

func (g *guard) commandFlag(w string) bool {
	rest, ok := strings.CutPrefix(w, "-")
	return ok && rest != "" && g.onlyLetters(rest) && strings.Contains(rest, "c")
}

const plainBodyChars = "_./=:%+@, -"

func (g *guard) noteQuote(w string) {
	if len(w) >= 2 && (w[0] == '\'' || w[0] == '"') && w[len(w)-1] == w[0] {
		w = w[1 : len(w)-1]
	}
	if !asciiOnly(w, plainBodyChars) {
		g.interpQuoted = true
	}
}

func (g *guard) bodyStart(clause string, words []string) (kind string, start int) {
	name := func(w string) string {
		return strings.TrimSuffix(lowerASCII(base(g.unquote(w))), ".exe")
	}
	for _, w := range words {
		if g.assignment(w) || oneOf(w, "!", "if", "then", "elif", "else", "while", "until", "do", "{") {
			continue
		}
		if oneOf(name(w), "grep", "egrep", "fgrep") && !opensSubst(clause) {
			t := lowerASCII(drop(clause, `'"\`))
			if !strings.Contains(t, "--fil") && !strings.Contains(t, "--sa") {
				return "", 0
			}
		}
		break
	}
	for i, w := range words {
		switch name(w) {
		case "eval":
			return "eval", i + 1
		case "bash", "sh", "zsh", "dash", "ksh", "su", "runuser", "flock":
			return "shc", i + 1
		}
	}
	return "", 0
}

func opensSubst(t string) bool {
	for _, open := range []string{"`", "$(", "<(", ">("} {
		if strings.Contains(t, open) {
			return true
		}
	}
	return false
}

func (g *guard) shellBody(clause, kind string) {
	words := g.tokenize(clause)
	start := 1
	if kind == "wrap" {
		if kind, start = g.bodyStart(clause, words); kind == "" {
			return
		}
	}
	g.interpQuoted, g.interpRaw = false, ""
	body := ""
	if kind == "eval" {
		for _, w := range words[min(start, len(words)):] {
			if body != "" {
				body += " "
			}
			body += g.unquoted(w)
			g.noteQuote(w)
		}
	} else {
		for i := start; i < len(words); i++ {
			if !g.commandFlag(g.unquoted(words[i])) {
				continue
			}
			if i++; i < len(words) {
				w := words[i]
				body = g.unquoted(w)
				g.noteQuote(w)
				if inner, ok := asWritten(w); ok {
					g.interpRaw = strings.ReplaceAll(inner, lineMark, "\n")
					g.interpQuoted = false
				}
			}
			break
		}
	}
	if body == "" {
		return
	}
	g.ambiguous(body)
	if !strings.Contains(body, ">") && !bodySet.has(chomp(g.lowerLocale(body))) {
		return
	}
	p := &g.place
	saved := *p
	p.first, p.sure = false, false
	text := body
	if g.interpRaw != "" {
		text = g.interpRaw
	}
	texts := []string{text}
	if nc := g.stripComments(text); nc != text {
		texts = append(texts, nc)
	}
	for _, t := range texts {
		p.back(saved.folder())
		var items []string
		g.interpLib = false
		for _, c := range g.splitClauses(t, false) {
			if g.nonblank(c) {
				items = g.bodyClause(c, clause, items)
			}
		}
	}
	p.back(saved.folder())
	p.first, p.sure = saved.first, saved.sure
}

var (
	libCallEnd  = regexp.MustCompile(`^[[:space:]]*[a-z][a-z0-9_]*([[:space:]]+[A-Za-z0-9_./-]+)*[[:space:]]*[)][[:space:]]*$`)
	libCallName = regexp.MustCompile(`^[a-z][a-z0-9]*(_[a-z0-9]+)+$`)
)

// asWritten is the text between the quotes of a body that the shell passes on
// unchanged.
func asWritten(w string) (string, bool) {
	if len(w) <= 2 || w[len(w)-1] != w[0] {
		return "", false
	}
	inner := w[1 : len(w)-1]
	switch w[0] {
	case '\'':
		return inner, !strings.Contains(inner, "'")
	case '"':
		return inner, !strings.ContainsAny(inner, "\"'\\$`!")
	}
	return "", false
}

func (g *guard) bodyWord(w string) {
	if !strings.HasPrefix(w, "-") {
		g.target(w, follow)
	}
	if v, ok := optValue(w); ok {
		g.target(v, follow)
	}
}

func (g *guard) bodyClause(clause, whole string, items []string) []string {
	clause, piped := unpipe(clause)
	if g.interpLib && libCallEnd.MatchString(clause) {
		panic(handBack{})
	}
	clause = g.spaceRedirects(clause)
	g.track(clause, piped)
	if lower := g.lowerLocale(clause); g.matches(armGitPat, lower) {
		g.checkCommit(clause, whole)
	}
	words := g.tokenize(clause)
	noSubst := !opensSubst(clause)
	plain := noSubst && !g.interpQuoted && g.onlyChars(clause, plainBodyChars)
	head := 0
	for head < len(words) && (bodySkipSet.has(words[head]) || plain && words[head] == "time") {
		head++
	}
	command := ""
	if head < len(words) {
		command = words[head]
	}
	quiet := oneOf(command, "sleep", "test", "[", "[[", "true", "false", ":", "echo", "printf")
	if len(items) > 0 && (anyOf(clause, "$><") || command != "" && !quiet && command != "for") {
		for _, w := range items {
			g.target(w, follow)
		}
	}
	readsOnly, inList := false, false
	switch {
	case command == "":
	case quiet:
		readsOnly = noSubst
	case command == "source" || command == ".":
		if plain {
			head += 2
			g.interpLib = true
		}
	case command == "for":
		if plain && head+2 < len(words) && words[head+2] == "in" && g.matches(forNamePat, words[head+1]) {
			head += 3
			inList = true
		}
	case g.interpLib && plain && len(words) > head+1 && libCallName.MatchString(command):
		panic(handBack{})
	case g.nameStart(g.ch(command, 0)) && len(words) == head+1:
		readsOnly = plain && g.matches(nameOrTimePat, command) ||
			g.interpRaw != "" && noSubst && g.matches(timeFormatPat, command)
	}
	for i := 0; i < len(words); {
		if next, ok := g.redirectTarget(words, i); ok {
			i = next
			continue
		}
		w := words[i]
		i++
		if i-1 < head || readsOnly {
			continue
		}
		if inList && !strings.Contains(w, "/") && !strings.HasPrefix(w, ".") {
			items = append(items, w)
			continue
		}
		g.bodyWord(w)
		if g.interpRaw != "" && anyOf(w, "'\"\\$`") {
			for _, c := range g.splitClauses(g.unquoted(w), false) {
				if g.nonblank(c) {
					for _, t := range g.tokenize(c) {
						g.bodyWord(t)
					}
				}
			}
		}
	}
	return items
}
