package maincheckout

import "strings"

type prefix struct {
	start, rest, dir, root string

	word     string
	plain    string
	unclosed bool
}

func (p *prefix) next(g *guard) {
	p.rest = g.trimLeft(p.rest)
	p.word = g.firstWord(p.rest)
	p.plain = p.word
	if !anyOf(p.word, `'"\`) {
		return
	}
	t := p.rest
	var u strings.Builder
	i := 0
word:
	for i < len(t) {
		c := g.ch(t, i)
		if g.isSpace(c) {
			break
		}
		switch c {
		case `\`:
			n := g.ch(t, i+1)
			u.WriteString(n)
			i += 1 + max(1, len(n))
			continue
		case "'":
			q, _, ok := strings.Cut(t[i+1:], "'")
			if !ok {
				p.unclosed = true
				i = len(t)
				break word
			}
			u.WriteString(q)
			i += 2 + len(q)
			continue
		case `"`, "$":
			q := `"`
			if c == "$" {
				if at(t, i+1) != '\'' {
					u.WriteString(c)
					i++
					continue
				}
				i++
				q = "'"
			}
			j := i + 1
			for j < len(t) {
				c = g.ch(t, j)
				if c == `\` {
					n := g.ch(t, j+1)
					if q == "'" {
						u.WriteByte('$')
					} else {
						u.WriteString(n)
					}
					j += 1 + max(1, len(n))
					continue
				}
				if c == q {
					break
				}
				u.WriteString(c)
				j += len(c)
			}
			if j >= len(t) {
				p.unclosed = true
				i = len(t)
				break word
			}
			i = j + 1
			continue
		}
		u.WriteString(c)
		i += len(c)
	}
	p.word = t[:min(i, len(t))]
	p.plain = u.String()
}

func (p *prefix) skip(n int) { p.rest = from(p.rest, n) }

func setOnce(field *string, v string) {
	if *field == "" {
		*field = v
	} else {
		*field = "$"
	}
}

func (p *prefix) options(g *guard, o []string) int {
	arg := func(i int) string {
		if i < len(o) {
			return o[i]
		}
		return ""
	}
	listed := func(i int, name string) bool { return strings.Contains(" "+arg(i)+" ", " "+name+" ") }
	for {
		p.next(g)
		w, raw := p.plain, p.word
		switch {
		case w == "--":
			p.skip(len(raw))
			return 0
		case strings.HasPrefix(w, "--"):
			name := longName(w)
			if listed(5, name) {
				return 1
			}
			if listed(4, name) {
				if name == arg(9) {
					setOnce(&p.dir, "$")
				}
				p.skip(len(raw))
				continue
			}
			if !listed(3, name) {
				return 2
			}
			p.skip(len(raw))
			_, v, ok := strings.Cut(w, "=")
			if !ok {
				p.next(g)
				p.skip(len(p.word))
				v = p.plain
			}
			if name == arg(7) {
				setOnce(&p.dir, v)
			}
			if name == arg(11) {
				setOnce(&p.root, v)
			}
		case len(w) > 1 && w[0] == '-':
			for k := 1; k < len(w); {
				c := g.ch(w, k)
				if strings.Contains(o[2], c) {
					return 1
				}
				if strings.Contains(o[0], c) {
					v := w[k+len(c):]
					if v == "" {
						p.skip(len(raw))
						p.next(g)
						raw = p.word
						v = p.plain
					}
					if c == arg(6) {
						setOnce(&p.dir, v)
					}
					if c == arg(10) {
						setOnce(&p.root, v)
					}
					break
				}
				if !strings.Contains(o[1], c) {
					return 2
				}
				if c == arg(8) {
					setOnce(&p.dir, "$")
				}
				k += len(c)
			}
			p.skip(len(raw))
		default:
			return 0
		}
	}
}

func (g *guard) stripPrefix(clause string) *prefix {
	p := &prefix{start: g.stripAssigns(clause)}
	p.rest = p.start
wrappers:
	for {
		p.next(g)
		w := p.word
		name := strings.TrimSuffix(lowerASCII(base(p.plain)), ".exe")
		if prefixSet.has(w) {
			p.skip(len(w))
			p.rest = g.stripAssigns(p.rest)
			continue
		}
		if w == "time" {
			p.skip(4)
			p.next(g)
			if p.word == "-p" {
				p.skip(2)
				p.next(g)
			}
			if p.word == "--" {
				p.skip(2)
			}
			p.rest = g.stripAssigns(p.rest)
			continue
		}
		r := 0
		switch name {
		case "command":
			p.skip(len(w))
			r = p.options(g, commandOptions)
		case "exec":
			p.skip(len(w))
			r = p.options(g, execOptions)
		case "nohup":
			p.skip(len(w))
			r = p.options(g, nohupOptions)
		case "chrt", "taskset", "ionice":
			p.skip(len(w))
			r = 2
		case "nice":
			p.skip(len(w))
			p.next(g)
			if digit(g.ch(p.word, 1)) && p.word[0] == '-' || strings.HasPrefix(p.word, "--") && digit(g.ch(p.word, 2)) {
				p.skip(len(p.word))
			}
			r = p.options(g, niceOptions)
		case "timeout":
			p.skip(len(w))
			r = p.options(g, timeoutOptions)
			if r == 0 {
				p.next(g)
				p.skip(len(p.word))
			}
		case "stdbuf":
			p.skip(len(w))
			r = p.options(g, stdbufOptions)
		case "env", "sudo":
			p.skip(len(w))
			opts := envOptions
			if name == "sudo" {
				opts = sudoOptions
			}
			for {
				if r = p.options(g, opts); r != 0 {
					break
				}
				p.next(g)
				if p.plain != "-" && !g.assignment(p.plain) {
					break
				}
				p.skip(len(p.word))
			}
		case "chroot":
			p.skip(len(w))
			r = p.options(g, chrootOptions)
			if r == 0 {
				p.next(g)
				p.skip(len(p.word))
				setOnce(&p.root, p.plain)
				setOnce(&p.dir, "/")
			}
		default:
			break wrappers
		}
		if p.unclosed || r == 1 {
			break
		}
		if r == 2 {
			if oneOf(name, "env", "sudo", "chroot") {
				setOnce(&p.dir, "$")
			}
			if oneOf(name, "sudo", "chroot") {
				setOnce(&p.root, "$")
			}
			saved := p.rest
			for {
				p.next(g)
				if p.word == "" || g.matches(armVerbPat, lowerASCII(p.plain)) {
					break
				}
				p.skip(len(p.word))
			}
			if p.word == "" {
				p.rest = saved
			}
			break
		}
	}
	if p.unclosed {
		p.rest = p.start
		for {
			p.rest = g.trimLeft(p.rest)
			w := g.firstWord(p.rest)
			if w == "" {
				p.rest = p.start
				break
			}
			if g.matches(armVerbPat, lowerASCII(strings.TrimPrefix(drop(w, `'"\`), "$"))) {
				break
			}
			p.skip(len(w))
		}
	}
	return p
}
