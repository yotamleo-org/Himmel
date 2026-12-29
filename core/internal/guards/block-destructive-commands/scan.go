package destructive

import (
	"strings"

	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

type kind byte

const (
	plainWord  kind = 'W'
	assignment kind = 'A'
	expanded   kind = 'X'
	globbed    kind = 'G'
	computed   kind = 'P'
)

func (k kind) unresolved() bool { return k == computed || k == expanded || k == globbed }

type word struct {
	text string
	kind kind
}

type words []word

func (ws words) text(i int) string {
	if i < len(ws) {
		return ws[i].text
	}
	return ""
}

func (ws words) join(from int) string {
	var b strings.Builder
	for _, w := range ws[min(from, len(ws)):] {
		b.WriteString(" " + w.text)
	}
	return b.String()
}

func classify(t shell.Token) word {
	switch {
	case t.Assignment:
		return word{t.Text, assignment}
	case t.Expands:
		return word{t.Text, expanded}
	case t.Globs:
		return word{t.Text, globbed}
	}
	return word{t.Text, plainWord}
}

func (c *check) gitAndGh(long bool) {
	relevant := long
	for _, s := range []string{"git", "gh", "reset", "clean", "push", "filter-branch"} {
		relevant = relevant || strings.Contains(c.lower, s)
	}
	if relevant {
		c.cd = c.contains(cdWord)
		c.protected = ""
		text := strings.TrimRight(lower(c.cmd), "\n")
		text = strings.ReplaceAll(text, "\\\r\n", "\\\n")
		c.scan(strings.ReplaceAll(text, "\r", "\n"), 0)
	}
	if long && (c.rmFlag || c.rmBlind || c.tool == powerShell) {
		deny("recursive rm")
	}
}

func (c *check) scan(t string, depth int) {
	if strings.Contains(t, "<<") {
		c.scanBodies(t)
	}
	if tokens, ok := shell.Tokenize(t); ok {
		if tokens.Heredoc || tokens.ANSIC {
			c.rmBlind = true
		}
		c.pass(tokens, depth, t)
		return
	}
	c.rmBlind = true
	flat := unwrap.Flatten(c.loc, t)
	if flat != t {
		if tokens, ok := shell.Tokenize(flat); ok {
			c.pass(tokens, depth, t)
			return
		}
	}
	if plain := unwrap.StripHeredocs(c.loc, flat); plain != flat {
		if tokens, ok := shell.Tokenize(plain); ok {
			c.pass(tokens, depth, "")
		}
	}
	c.scanLines(t, depth)
}

func (c *check) scanLines(t string, depth int) {
	for line := range strings.SplitSeq(strings.ReplaceAll(t, "\\\n", ""), "\n") {
		if tokens, ok := shell.Tokenize(line); ok {
			c.pass(tokens, depth, "")
		} else {
			c.scanText(line)
		}
	}
}

func (c *check) scanText(line string) {
	t := stripQuotes(line)
	if m := gitOrGh.Find(c.loc, t); m != nil {
		_, tail, _ := strings.Cut(t, m[0])
		c.unresolvedGit(tail)
	}
}

func (c *check) scanBodies(s string) {
	var pending []string
	for line := range strings.SplitSeq(strings.ReplaceAll(s, "\\\n", ""), "\n") {
		if len(pending) > 0 {
			text := line
			delim, tabs := strings.CutPrefix(pending[0], "-")
			if tabs {
				text = strings.TrimLeft(line, "\t")
			}
			if text == delim {
				pending = pending[1:]
			} else {
				c.bodyLine(line)
			}
			continue
		}
		for rest := line; ; {
			m := bodyOpener.Find(c.loc, rest)
			if m == nil {
				break
			}
			d := stripQuotes(m[3])
			if m[2] != "" {
				d = "-" + d
			}
			pending = append(pending, d)
			_, rest, _ = strings.Cut(rest, m[0])
		}
	}
}

func (c *check) bodyLine(line string) {
	if bodyReset.Match(c.loc, line) {
		deny("git reset --hard")
	}
	if bodyClean.Match(c.loc, line) {
		deny("git clean -f")
	}
	if bodyFilter.Match(c.loc, line) {
		deny("git filter-branch")
	}
	if m := bodyPush.Find(c.loc, line); m != nil {
		if unresPushForce.Match(c.loc, m[3]) || bodyPlus.Match(c.loc, m[3]) {
			deny("force push")
		}
	}
}

func (c *check) nestedText(v string) (string, bool) {
	v = strings.TrimPrefix(c.loc.TrimSpaceLeft(v), "!")
	first := strings.IndexFunc(v, c.loc.IsSpace)
	last := strings.LastIndexFunc(v, c.loc.IsSpace)
	if first < 0 {
		return "", false
	}
	return v, strings.Contains(v[:last], "git") || strings.Contains(v[first:], "git")
}

type frame struct {
	kind  byte
	words words
}

func (c *check) pass(tokens shell.Tokens, depth int, bodies string) {
	var nested []string
	segments := make([]words, len(tokens.Separators))
	for _, t := range tokens.Words {
		if t.Redirect == "" {
			segments[t.Segment] = append(segments[t.Segment], classify(t))
		}
		if depth >= 2 {
			continue
		}
		v := t.Text
		if t.Assignment {
			_, v, _ = strings.Cut(v, "=")
		}
		if n, ok := c.nestedText(v); ok {
			nested = append(nested, n)
		}
		if _, tail, ok := strings.Cut(v, "="); ok {
			if n, ok := c.nestedText(tail); ok {
				nested = append(nested, n)
			}
		}
	}
	top := c.top
	if depth > 0 {
		c.top = false
	}
	stack := []frame{{kind: 'T'}}
	push := func(k byte, substitution bool) {
		if substitution {
			f := &stack[len(stack)-1]
			f.words = append(f.words, word{"$", computed})
		}
		stack = append(stack, frame{kind: k})
	}
	for i, sep := range tokens.Separators {
		f := &stack[len(stack)-1]
		f.words = append(f.words, segments[i]...)
		switch sep {
		case "$(", "<(", ">(":
			push('P', true)
		case "`":
			if f.kind == 'B' {
				c.command(f.words)
				stack = stack[:len(stack)-1]
			} else {
				push('B', true)
			}
		case "(":
			push('S', false)
		case ")":
			c.command(f.words)
			if len(stack) > 1 {
				stack = stack[:len(stack)-1]
			} else {
				f.words = nil
			}
		default:
			c.command(f.words)
			f.words = nil
		}
	}
	for i := len(stack) - 1; i >= 0; i-- {
		c.command(stack[i].words)
	}
	for _, n := range nested {
		c.scan(n, depth+1)
	}
	if tokens.Heredoc && bodies != "" {
		c.top = false
		c.scanLines(bodies, depth)
	}
	c.top = top
}

func basename(s string) string {
	s = s[strings.LastIndexByte(s, '/')+1:]
	return s[strings.LastIndexByte(s, '\\')+1:]
}

func (c *check) blinds(w string) bool {
	first := strings.IndexFunc(w, c.loc.IsSpace)
	if first < 0 {
		return false
	}
	last := strings.LastIndexFunc(w, c.loc.IsSpace)
	return strings.Contains(w[first:], "rm") || strings.Contains(w[:last], "rm")
}

func (c *check) command(ws words) {
	assigned, seen := false, false
	for i, w := range ws {
		if c.blinds(w.text) {
			c.rmBlind = true
		}
		if w.kind == assignment {
			assigned = true
			continue
		}
		if !seen {
			seen = true
			b := ""
			switch w.kind {
			case computed, globbed:
				b = "-"
			case expanded:
				if b = basename(c.withoutExpansions(w.text)); b == "" {
					b = "-"
				}
			case plainWord, assignment:
			}
			if b == "-" {
				c.git(ws, i+1, assigned, true)
			} else if b != "" {
				c.invoke(b, ws, i+1, assigned)
			}
			if b != "" {
				continue
			}
		}
		if w.kind != computed {
			c.invoke(basename(w.text), ws, i+1, assigned)
		}
	}
}

func (c *check) invoke(program string, ws words, from int, assigned bool) {
	switch program {
	case "git", "git.exe":
		c.git(ws, from, assigned, false)
	case "gh", "gh.exe":
		c.gh(ws, from)
	case "rm", "rm.exe":
		for _, w := range ws[from:] {
			if w.kind == plainWord && w.text == "--" {
				return
			}
			if strings.HasPrefix(w.text, "--r") {
				c.rmFlag = true
				return
			}
		}
	}
}

func (c *check) withoutExpansions(s string) string {
	for n := 0; ; n++ {
		m := expansion.Find(c.loc, s)
		if m == nil {
			return s
		}
		if n >= maxExpansions {
			deny(tooMany)
		}
		s = strings.Replace(s, m[0], "", 1)
	}
}
