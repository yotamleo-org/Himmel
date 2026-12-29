package blockeditlivesettings

import (
	"runtime"
	"slices"
	"strings"
)

const mark = "\x01"

type agyState struct{ quotedHead int }

func unmarked(w string) string { return strings.TrimSuffix(w, mark) }

func agyReads(verb string) bool { return oneOf(verb, "list", "validate", "help", "-h", "--help") }

func (g *guard) agySegment(words []string) bool {
	if g.agyScan(false, words) || g.agyScan(true, words) {
		return true
	}
	first := unmarked(words[0])
	if !oneOf(first, "!", "then", "else", "do", "nocorrect", "noglob", "-", "if", "elif", "while", "until", "time", "coproc", "repeat", "function") &&
		!(len(first) > 1 && first[0] == '=') && !strings.Contains(first, "{") && !g.lowerAssign(first) && g.agy.quotedHead == -1 {
		return false
	}
	head, ok := g.agyHead(words)
	if !ok {
		return true
	}
	return len(head) > 0 && (g.agyScan(false, head) || g.agyScan(true, head))
}

func (g *guard) agyHead(words []string) ([]string, bool) {
	n, i, changed := len(words), 0, false
	get := func(i int) string {
		if i < n {
			return words[i]
		}
		return ""
	}
skip:
	for ; i < n; i++ {
		switch unmarked(words[i]) {
		case "!", "{", "then", "else", "do", "nocorrect", "noglob", "-":
		case "if", "elif", "while", "until":
			if get(i+1) == "[["+mark {
				for i+1 < n && words[i+1] != "]]" {
					i++
				}
				i++
			}
		case "time":
			if get(i+1) == "-p" {
				i++
			}
			if get(i+1) == "--" {
				i++
			}
		case "coproc":
			if get(i+2) == "{"+mark {
				i++
			}
		case "repeat":
			i++
		case "function":
			for i+1 < n && words[i+1] != "{"+mark {
				i++
			}
		default:
			break skip
		}
		changed = true
	}
	j := i
	for j < n && j != g.agy.quotedHead && g.lowerAssign(words[j]) {
		j++
	}
	if j >= n {
		return nil, true
	}
	w := words[j]
	out := slices.Clone(words[i:j])
	if j == g.agy.quotedHead {
		w, changed = "./"+w, true
	} else {
		if len(w) > 1 && w[0] == '=' {
			w, changed = w[1:], true
		}
		if strings.HasSuffix(w, mark) && strings.Contains(w, "{") {
			expanded, found, ok := g.agyBraces(unmarked(w))
			if !ok {
				return nil, false
			}
			if found {
				return append(append(out, expanded...), words[j+1:]...), true
			}
		}
	}
	if !changed {
		return nil, true
	}
	return append(append(out, w), words[j+1:]...), true
}

func (g *guard) agyBraces(word string) (expanded []string, found, ok bool) {
	stack := []string{word}
	size := g.size(word)
	var out []string
	for len(stack) > 0 {
		w := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		type opening struct {
			at               int
			comma, parameter bool
		}
		var open []opening
		from, to := -1, -1
		for k := 0; k < len(w); k++ {
			switch w[k] {
			case '{':
				open = append(open, opening{at: k, parameter: k > 0 && w[k-1] == '$'})
			case ',':
				if len(open) > 0 {
					open[len(open)-1].comma = true
				}
			case '}':
				if len(open) == 0 {
					continue
				}
				o := open[len(open)-1]
				open = open[:len(open)-1]
				if o.parameter {
					continue
				}
				if o.comma {
					if from < 0 || o.at < from {
						from, to = o.at, k
					}
				} else if g.match(braceSequenceRE, w[o.at+1:k]) {
					return nil, found, false
				}
			}
		}
		if from < 0 {
			out = append(out, w)
			continue
		}
		if !found && g.size(word) > 256 {
			return nil, found, false
		}
		found = true
		size -= g.size(w)
		var alts []string
		body, start, depth := w[from+1:to], 0, 0
		for k := 0; k < len(body); k++ {
			switch body[k] {
			case '{':
				depth++
			case '}':
				depth--
			case ',':
				if depth == 0 {
					alts = append(alts, body[start:k])
					start = k + 1
				}
			}
		}
		alts = append(alts, body[start:])
		for _, alt := range slices.Backward(alts) {
			x := w[:from] + alt + w[to+1:]
			stack = append(stack, x)
			size += g.size(x)
		}
		if len(stack)+len(out) > 64 || size > 4096 {
			return nil, found, false
		}
	}
	for _, w := range out {
		if w == "" {
			continue
		}
		if anyOf(w, "$*?[{") {
			w += mark
		}
		expanded = append(expanded, w)
	}
	return expanded, found, true
}

func (g *guard) agyScan(marked bool, words []string) bool {
	state, first, appends := 0, true, false
	for _, w := range words {
		if w == "" {
			continue
		}
		b := base(unmarked(w))
		if first {
			if g.lowerAssign(w) {
				if !g.match(agyAssignRE, w) {
					state = 0
					if marked {
						state = 1
					}
				}
				continue
			}
			first = false
			if strings.Contains(b, "$") ||
				marked && !oneOf(b, "{", "[", "[[") && anyOf(b, "{*?[") ||
				strings.Contains(w, "${") && strings.Contains(b, "}") {
				state = 1
				continue
			}
		}
		if oneOf(b, "xargs", "parallel", "entr") {
			appends = true
		}
		switch state {
		case 0:
			if b == "agy" {
				state = 1
			}
		case 1:
			if oneOf(w, "plugin", "plugins", "mcp") || strings.HasSuffix(w, mark) {
				state = 2
			}
		case 2:
			if !agyReads(w) {
				return true
			}
			state = 0
		}
	}
	return state == 2 && appends
}

func records(s string) []string {
	return strings.Split(strings.TrimSuffix(s, mark), mark)
}

func maskQuotedRedirects(s string) string {
	var out strings.Builder
	for _, record := range records(s) {
		quote := byte(0)
		for i := 0; i < len(record); i++ {
			c := record[i]
			switch {
			case quote != 0 && c == quote:
				quote = 0
			case quote != 0 && c == '<':
				c = 2
			case quote != 0 && c == '>':
				c = 3
			case quote == 0 && (c == '"' || c == '\''):
				quote = c
			}
			out.WriteByte(c)
		}
	}
	return chomp(out.String())
}

func groupsAsStars(s string) string {
	var out strings.Builder
	for _, record := range records(s) {
		var open []int
		ends, isEnd := map[int]int{}, map[int]bool{}
		for i := 0; i < len(record); i++ {
			c := record[i]
			switch {
			case in(c, " \t\n;&<>"):
				open = nil
			case c == '(':
				inWord := i > 0 && (!in(record[i-1], " \t\n;&|<>()$=") || record[i-1] == ')' && isEnd[i-1])
				if inWord {
					open = append(open, i)
				} else {
					open = append(open, -1)
				}
			case c == ')' && len(open) > 0:
				o := open[len(open)-1]
				open = open[:len(open)-1]
				if o >= 0 && i > o+1 {
					ends[o], isEnd[i] = i, true
				}
			}
		}
		for i := 0; i < len(record); i++ {
			if end, ok := ends[i]; ok {
				out.WriteByte('*')
				i = end
				continue
			}
			out.WriteByte(record[i])
		}
	}
	return chomp(out.String())
}

func (g *guard) agyText(text string) bool {
	defer g.plain()()
	defer func(old int) { g.agy.quotedHead = old }(g.agy.quotedHead)
	g.agy.quotedHead = -1
	s := strings.ReplaceAll(chomp(g.lower(text)), "\\\n", "")
	if anyOf(s, `"'`) && anyOf(s, "<>") {
		s = maskQuotedRedirects(s)
	}
	s = chomp(drop(s, `"'`))
	s = agyRedirectRE.ReplaceAll(g.loc, s, func([]string) string { return " " })
	if g.agySegments(s) {
		return true
	}
	if !g.match(agyGroupRE, s) {
		return false
	}
	grouped := groupsAsStars(s)
	return grouped != "" && grouped != s && g.agySegments(grouped)
}

var segmentsOf = strings.NewReplacer("(", " ", ")", " ", "`", " ", ";", "\n", "&", "\n", "|", "\n")

func (g *guard) agySegments(s string) bool {
	for line := range strings.SplitSeq(chomp(segmentsOf.Replace(s)), "\n") {
		list := words(line)
		if len(list) == 0 {
			continue
		}
		for i, w := range list {
			if anyOf(w, "$*?[{") {
				list[i] = w + mark
			}
		}
		if g.agySegment(list) {
			return true
		}
	}
	return false
}

func (g *guard) subscriptAssign(x string) bool {
	m := g.find(subscriptRE, x)
	if m == nil {
		return false
	}
	depth := 1
	for i := len(m[0]); i < len(x); i++ {
		switch x[i] {
		case '[':
			depth++
		case ']':
			if depth--; depth == 0 {
				rest := x[i+1:]
				return strings.HasPrefix(rest, "=") || strings.HasPrefix(rest, "+=")
			}
		}
	}
	return false
}

func (g *guard) mayBeAgy(word string) bool {
	b := base(word)
	if strings.Contains(b, "$") {
		return true
	}
	for {
		m := g.find(plainPairRE, b)
		if m == nil {
			break
		}
		b = firstMatch(b, m[0], "*")
	}
	return globber{extended: runtime.GOOS != "darwin"}.match(b, "agy")
}

type agyLevel struct {
	first, nested, shell, subscript bool
	quotedHead                      int
	starts                          bool
	previous                        string
}

type agyGroup struct {
	state, depth, count int
	word                string
	isHead              bool
	before              []string
}

const agySplit = "\x02"

func (g *guard) agyCommand() bool {
	g.agy.quotedHead = -1
	if !g.tok {
		return g.agyText(g.cmd)
	}
	defer func() { g.agy.quotedHead = -1 }()
	var (
		words    []string
		saved    []string
		levels   []agyLevel
		group    agyGroup
		ticks    bool
		assigned bool
		resumed  bool
	)
	at := agyLevel{first: true, starts: true, quotedHead: -1}
	restore := func() []string {
		text := before(saved[len(saved)-1], "\n")
		saved = saved[:len(saved)-1]
		if text == "" {
			return nil
		}
		return strings.Split(strings.TrimSuffix(text, agySplit), agySplit)
	}
	i := 0
	for s, sep := range g.seps {
		for ; i < len(g.w) && g.w[i].Segment == s; i++ {
			t := g.w[i]
			if t.Redirect != "" {
				continue
			}
			if at.first && t.Assignment {
				assigned = true
				continue
			}
			if at.first && t.Globs && !resumed && !t.Quoted && g.subscriptAssign(t.Text) {
				assigned, at.subscript = false, true
				continue
			}
			assigned = false
			w := t.low
			if at.first {
				at.first = false
				if t.Quoted && g.match(upperAssign, t.Text) {
					g.agy.quotedHead = len(words)
				}
				switch base(w) {
				case "bash", "sh", "zsh", "dash", "ksh":
					at.shell = true
				case "eval", "xargs", "ssh", "sudo", "env", "timeout", "nohup", "nice", "watch", "time", "command", "exec", "setsid", "stdbuf", "flock":
					at.nested = true
				}
			} else if at.shell {
				if strings.HasPrefix(w, "-") {
					if c := g.ch(w, 1); c != "" && c != "-" && strings.Contains(w[1+len(c):], "c") {
						at.nested = true
					}
				} else if !oneOf(at.previous, "-o", "+o", "-O", "+O", "--rcfile", "--init-file") && !at.nested {
					at.shell = false
				}
			}
			at.previous = w
			if at.nested && g.agyText(w) {
				return true
			}
			if t.Expands || t.Globs {
				w += mark
			}
			words = append(words, w)
		}
		opens, closes := false, false
		switch sep {
		case "$(", "<(", ">(":
			opens = true
		case "`":
			opens, closes = !ticks, ticks
		case ")":
			closes = len(levels) > 0
		}
		if opens {
			if sep == "`" {
				ticks = true
			}
			group.state = 0
			level := at
			level.quotedHead = g.agy.quotedHead
			level.first = at.first && assigned && !at.subscript
			if !level.first {
				words = append(words, "$()"+mark)
			}
			saved = append(saved, chomp(strings.Join(words, agySplit)))
			levels = append(levels, level)
			words, assigned, resumed = nil, false, false
			at = agyLevel{first: true, starts: true}
			g.agy.quotedHead = -1
			continue
		}
		if len(words) > 0 && g.agySegment(words) {
			return true
		}
		if closes {
			group.state = 0
		} else if len(levels) == 0 && (group.state != 0 || sep == "(") && g.agyGroupStep(&group, words, sep, at.starts) {
			return true
		}
		at = agyLevel{first: true, starts: at.starts}
		words, assigned, resumed = nil, false, false
		g.agy.quotedHead = -1
		switch sep {
		case "(":
			at.starts = group.state == 0
		case ")":
			at.starts = false
		default:
			at.starts = true
		}
		if closes {
			if sep == "`" {
				ticks = false
			}
			at = levels[len(levels)-1]
			at.previous = before(at.previous, "\n")
			levels = levels[:len(levels)-1]
			words = restore()
			g.agy.quotedHead = at.quotedHead
			resumed = true
		}
	}
	if len(words) > 0 && g.agySegment(words) {
		return true
	}
	g.agy.quotedHead = -1
	for len(saved) > 0 {
		if words = restore(); len(words) > 0 && g.agySegment(words) {
			return true
		}
	}
	return false
}

func (g *guard) agyGroupStep(s *agyGroup, words []string, sep string, starts bool) bool {
	n := len(words)
	switch s.state {
	case 1:
		s.count += n
		switch sep {
		case "(":
			s.depth++
		case ")":
			s.depth--
		}
		if s.depth == 0 {
			s.state = 2
			if s.count == 0 {
				s.state = 0
			}
		}
		return false
	case 2:
		if sep == "(" && n <= 1 {
			s.word += "*"
			if n == 1 {
				s.word += words[0]
			}
			s.word = unmarked(s.word)
			s.state, s.depth, s.count = 1, 1, 0
			return false
		}
		s.state = 0
		if n > 0 {
			head := s.word + "*" + unmarked(words[0])
			if !s.isHead || g.mayBeAgy(head) {
				if g.agySegment(append(append(slices.Clone(s.before), head+mark), words[1:]...)) {
					return true
				}
			}
		}
		if !s.isHead || g.mayBeAgy(s.word+"*") {
			if g.agySegment(append(append(slices.Clone(s.before), s.word+"*"+mark), words...)) {
				return true
			}
		}
	}
	if sep != "(" || n == 0 || !starts {
		return false
	}
	s.word = unmarked(words[n-1])
	if strings.HasSuffix(s.word, "=") {
		return false
	}
	k := 0
	for k < n-1 && slices.Contains(reservedWords, unmarked(words[k])) {
		k++
	}
	if head := unmarked(words[k]); slices.Contains(reservedWords, head) || oneOf(head, "[[", "((", "for", "foreach", "select", "case", "function") {
		return false
	}
	for k < n-1 && g.lowerAssign(words[k]) {
		k++
	}
	s.isHead = k >= n-1
	s.before = slices.Clone(words[:n-1])
	s.state, s.depth, s.count = 1, 1, 0
	return false
}
