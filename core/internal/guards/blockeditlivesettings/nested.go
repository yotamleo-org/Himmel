package blockeditlivesettings

import (
	"os"
	"slices"
	"strconv"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

const (
	maxNested = 3
	maxBodies = 16
)

type tally struct {
	count int
	file  string
}

func (g *guard) denyUnlessBypassed(why string) {
	if !g.bypassed() {
		g.denyCommand(why)
		g.refuse()
	}
}

func (g *guard) spend() bool {
	if g.tally == nil {
		if g.depth != "0" {
			file := g.env("HIMMEL_LSB_TALLY")
			if file == "" {
				return false
			}
			g.tally = &tally{file: g.full(file)}
		} else {
			dir := g.env("TMPDIR")
			if dir == "" {
				dir = "/tmp"
			}
			probe, err := os.CreateTemp(g.full(dir), "lsb-tally.")
			if err != nil {
				return false
			}
			probe.Close()
			os.Remove(probe.Name())
			g.tally = &tally{}
		}
	}
	t := g.tally
	if t.file == "" {
		t.count++
		return t.count <= maxBodies
	}
	if !g.isFile(t.file) {
		return false
	}
	f, err := os.OpenFile(t.file, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	if _, err := f.WriteString("x"); err != nil {
		return false
	}
	info, err := f.Stat()
	return err == nil && info.Size() <= maxBodies
}

func (g *guard) judgeBody(body string) {
	if body == "" {
		return
	}
	depth, _ := strconv.Atoi(g.depth)
	if depth >= maxNested {
		g.denyUnlessBypassed(tooDeepReason)
		return
	}
	if !g.spend() {
		g.denyUnlessBypassed(tooManyReason)
		return
	}
	bases := ""
	for _, b := range g.bases {
		bases += b + "\n"
	}
	env := append(slices.Clone(g.input.Env),
		"HIMMEL_LSB_DEPTH="+strconv.Itoa(depth+1),
		"HIMMEL_LSB_TALLY="+g.tally.file,
		"HIMMEL_LSB_CDB="+bases,
		"HIMMEL_LSB_CDUNK="+g.basesUnknown)
	inner := &guard{
		input:     guards.Input{Env: env, Dir: g.input.Dir},
		scripts:   g.scripts,
		caller:    g.caller,
		tools:     g.tools,
		loc:       g.caller,
		home:      g.home,
		tool:      bash,
		canonMode: g.canonMode,
		canonRuns: g.canonRuns,
		tally:     g.tally,
		fence:     g.fence,
		git:       g.git,
		own:       g.own,
	}
	inner.cmd = chomp(hookjson.Repair(body))
	inner.cwd = chomp(hookjson.Repair(g.cwd))
	d := inner.run(inner.judge)
	g.say(d.Message)
	if d.Refuse {
		g.say(name, bodyOfText, g.cmd, "\n")
		g.refuse()
	}
}

func (g *guard) judgeBodies() {
	text := func(i int) string {
		if i < len(g.w) {
			return g.w[i].Text
		}
		return ""
	}
	segment, command, value, shellSeen, wrapper := -1, false, false, false, ""
	for i := 0; i < len(g.w); i++ {
		w, body, isCommand := g.w[i], "", false
		inside := func(j int) bool { return j < len(g.w) && g.w[j].Segment == w.Segment }
		if w.Segment != segment {
			segment, command, value, wrapper = w.Segment, true, false, ""
		}
		if command && w.Redirect == "" {
			switch {
			case value:
				value = false
			case wrapper != "" && w.low != "" && (w.low[0] == '-' || isDigit(w.low[:1])):
				value = g.takesValue(wrapper, w.low)
				if wrapper == "env" {
					body = g.envText(i, text)
				}
			case w.Assignment:
			default:
				switch leaf := base(w.low); {
				case oneOf(leaf, "if", "then", "else", "elif", "do", "while", "until", "!", "{"):
				case slices.Contains(wrappers, leaf):
					wrapper = leaf
				default:
					command, isCommand = false, true
				}
			}
		}
		leaf := base(w.low)
		if slices.Contains(shells, leaf) || oneOf(leaf, "eval", "source", ".") {
			shellSeen = true
		}
		if slices.Contains(shells, leaf) {
			if found, ok := g.shellBody(i); ok {
				body = found
			}
		} else if leaf == "eval" && isCommand {
			for i+1 < len(g.w) && inside(i+1) {
				i++
				if g.w[i].Redirect == "" {
					if body != "" {
						body += " "
					}
					body += g.w[i].Text
				}
			}
		}
		g.judgeBody(body)
	}
	if !shellSeen {
		return
	}
	for _, w := range g.w {
		if strings.HasSuffix(w.Redirect, "<<<") {
			g.judgeBody(w.Text)
		}
	}
}

func (g *guard) shellBody(i int) (string, bool) {
	code, skips := false, false
	for j := i + 1; j < len(g.w) && g.w[j].Segment == g.w[i].Segment; j++ {
		if g.w[j].Redirect != "" {
			continue
		}
		if skips {
			skips = false
			continue
		}
		w, unclear := g.w[j].Text, false
		signed := w != "" && (w[0] == '-' || w[0] == '+')
		switch {
		case oneOf(w, "-o", "+o", "-O", "+O", "--rcfile", "--init-file"):
			skips, unclear = true, code
		case oneOf(w, "-", "--", "+c"):
			unclear = true
		case strings.HasPrefix(w, "--"):
			unclear = code
		case w == "-c":
			unclear, code = code, true
		case signed && g.size(w) == 2:
			unclear = code
		case signed:
			unclear = true
		default:
			return w, code
		}
		if !unclear {
			continue
		}
		body := ""
		for k := i + 1; k < len(g.w) && g.w[k].Segment == g.w[i].Segment; k++ {
			if g.w[k].Redirect == "" {
				if body != "" {
					body += "\n"
				}
				body += g.w[k].Text
			}
		}
		return body, true
	}
	return "", false
}

func (g *guard) envText(i int, text func(int) string) string {
	w := g.w[i]
	body, next := "", -1
	switch {
	case star("--s*=*", w.low):
		body, next = after(w.Text, "="), i+1
	case strings.HasPrefix(w.low, "--s"):
		body, next = text(i+1), i+2
	case strings.HasPrefix(w.low, "--"):
	default:
		options := strings.TrimPrefix(w.low, "-")
		if at := strings.IndexAny(options, "ucs"); at >= 0 && options[at] == 's' {
			body, next = w.Text[len(w.low)-len(options)+at+1:], i+1
			if body == "" {
				body, next = text(i+1), i+2
			}
		}
	}
	if next >= 0 {
		for j := next; j < len(g.w) && g.w[j].Segment == w.Segment; j++ {
			if g.w[j].Redirect == "" {
				g.denyUnlessBypassed(splicedReason)
			}
		}
	}
	if first := drop(g.firstWord(g.trimLeft(body)), `'"`); strings.HasPrefix(first, "-") || strings.Contains(first, "=") {
		g.denyUnlessBypassed(envFirstWord)
	}
	if strings.Contains(body, `\`) || strings.Contains(body, "${") {
		if d, ok := decodeEnvText(body); ok && !d.nestedEnv &&
			(!d.expands || oneOf(d.first, "echo", "printf", "true", "false", "pwd", "test", "cat", "ls")) {
			return d.body
		}
		g.denyUnlessBypassed(envEscapes)
	}
	return body
}

type envCommand struct {
	body, first        string
	nestedEnv, expands bool
}

var envEscapeChars = map[byte]string{'n': "\n", 't': "\t", 'r': "\r", 'f': "\f", 'v': "\v"}

func isPlainName(s string) bool {
	if s == "" || isDigit(s[:1]) {
		return false
	}
	return !strings.ContainsFunc(s, func(r rune) bool {
		return r != '_' && (r < '0' || r > '9') && (r|0x20 < 'a' || r|0x20 > 'z')
	})
}

func decodeEnvText(t string) (d envCommand, ok bool) {
	quote, literal, word, inWord := byte(0), "", "", false
	flush := func() {
		if literal != "" {
			word += "'" + strings.ReplaceAll(literal, "'", `'\''`) + "'"
			literal = ""
		}
	}
	endWord := func() {
		flush()
		if inWord {
			if d.body == "" {
				d.first = strings.ReplaceAll(word, "'", "")
			} else {
				d.body += " "
			}
			if word == "'env'" || strings.HasSuffix(word, "/env'") {
				d.nestedEnv = true
			}
			if word == "" {
				word = "''"
			}
			d.body += word
		}
		word, inWord = "", false
	}
	for k := 0; k < len(t); {
		c := t[k]
		k++
		switch {
		case quote == 0 && in(c, " \t\n\v\f\r"):
			endWord()
		case quote == 0 && (c == '\'' || c == '"'):
			quote, inWord = c, true
		case quote == 0 && c == '#' && !inWord:
			return d, false
		case quote != 0 && c == quote:
			quote = 0
		case quote != '\'' && c == '$':
			if at(t, k) != '{' {
				return d, false
			}
			name, _, closed := strings.Cut(t[k+1:], "}")
			if !closed || !isPlainName(name) {
				return d, false
			}
			k += len(name) + 2
			flush()
			word += `"${` + name + `}"`
			inWord, d.expands = true, true
		case c == '\\':
			e := at(t, k)
			if k >= len(t) {
				return d, false
			}
			k++
			switch {
			case e == '\\' || e == '\'' || quote != '\'' && in(e, `"#$`):
				literal += string(e)
			case quote != '\'' && envEscapeChars[e] != "":
				literal += envEscapeChars[e]
			case quote == 0 && e == '_':
				endWord()
				continue
			case quote == '"' && e == '_':
				literal += " "
			default:
				return d, false
			}
			inWord = true
		default:
			literal += t[k-1 : k]
			inWord = true
		}
	}
	if quote != 0 {
		return d, false
	}
	endWord()
	return d, !strings.HasPrefix(d.first, "-") && !strings.Contains(d.first, "=")
}
