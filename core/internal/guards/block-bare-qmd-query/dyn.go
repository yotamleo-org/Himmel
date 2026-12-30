package bareqmd

import (
	"regexp"
	"slices"
	"strings"

	"himmel/core/internal/shell"
)

var (
	candidates = []string{"tmux", "screen", "pwsh", "powershell"}
	globbed    = []string{"tmux", "screen", "pwsh", "powershell", "tmux.exe", "screen.exe", "pwsh.exe", "powershell.exe"}
	wrappers   = strings.Fields("sudo doas nice ionice chrt taskset stdbuf setsid nohup command builtin exec time timeout env xargs if then else elif do while until ! eval watch unbuffer")

	body     = regexp.MustCompile(`(^|[^[:alnum:]_.-])(tmux|screen|pwsh|powershell)(\.exe)?([^[:alnum:]_.-]|$)`)
	duration = regexp.MustCompile(`^[0-9.]+[smhd]?$`)
	assigned = regexp.MustCompile(`^[a-z_][a-z0-9_]*=`)
)

const (
	// A step budget for the whole scan, which re-reads nested substitutions.
	maxSteps = 4 << 20
	maxStars = 6
)

type programs struct {
	denied, unsure bool
	steps          int
}

func (p *programs) stop() bool { return p.denied || p.unsure }

func baseName(w string) string { return w[strings.LastIndexByte(w, '/')+1:] }

func candidate(w string) bool {
	return slices.Contains(candidates, strings.TrimSuffix(baseName(w), ".exe"))
}

func (p *programs) glob(w string) bool {
	b := baseName(w)
	if !strings.ContainsAny(b, "*?[") {
		return false
	}
	for strings.Contains(b, "**") {
		b = strings.ReplaceAll(b, "**", "*")
	}
	if strings.Count(b, "*") > maxStars || strings.Contains(b, "[:") || strings.Contains(b, "[=") || strings.Contains(b, "[.") {
		p.unsure = true
		return false
	}
	return slices.ContainsFunc(globbed, func(name string) bool { return shell.Glob(b, name) })
}

func tailOK(w string) bool {
	if !strings.HasPrefix(w, "/") {
		return false
	}
	b := baseName(w)
	return !strings.ContainsAny(b, "$`*?[") && !candidate(b)
}

// functionBody is the text between the braces that follow a function's name.
func functionBody(t string, k int) string {
	depth, start := 0, -1
	for ; k < len(t); k++ {
		switch c := t[k]; {
		case c == '{':
			if start < 0 {
				start = k + 1
			}
			depth++
		case c == '}' && depth > 0:
			depth--
			if depth == 0 {
				return t[start:k]
			}
		case start < 0 && c != ' ' && c != '(' && c != ')' && c != '\t':
			return ""
		}
	}
	if start >= 0 {
		return t[start:]
	}
	return ""
}

func dangerous(text string) bool {
	return body.MatchString(text) || strings.Contains(text, "$(") || strings.Contains(text, "`")
}

func cut(s string, from, to int) string {
	from, to = min(from, len(s)), min(to, len(s))
	if to <= from {
		return ""
	}
	return s[from:to]
}

type span struct{ from, to int }

func nameByte(b byte) bool { return b == '_' || b >= '0' && b <= '9' || b >= 'a' && b <= 'z' }

func (p *programs) check(t string, level int, arithmetic bool) {
	n := len(t)
	if level > 4 {
		p.denied = true
		return
	}
	at := func(i int) byte {
		if i < n {
			return t[i]
		}
		return 0
	}
	aliasDanger, functionDanger, bound := " ", " ", " "
	position, wrapper, alias, function := true, false, false, false
	wrapperOption, variableMode := false, 0
	aliasName := ""
	for i := 0; i < n; {
		p.steps++
		if p.steps > maxSteps {
			p.unsure = true
			return
		}
		switch t[i] {
		case ' ', '\t':
			i++
			continue
		case ';', '|', '&', '{', '}', '(', ')':
			position, wrapper, wrapperOption, alias, aliasName, variableMode = true, false, false, false, "", 0
			i++
			continue
		case '<', '>':
			for i < n && strings.IndexByte("<>&|", t[i]) >= 0 {
				i++
			}
			if at(i) == '(' {
				continue
			}
			for i < n && (t[i] == ' ' || t[i] == '\t') {
				i++
			}
			for i < n && strings.IndexByte(" \t;&|()<>", t[i]) < 0 {
				i++
			}
			continue
		}
		if !position && !alias && variableMode == 0 {
			end := strings.IndexAny(t[i:], ";|&(){}<>$`")
			if end < 0 {
				end = n - i
			}
			if end > 0 {
				p.steps += end
				if !strings.Contains(t[i:i+end], "-v") {
					i += end
					continue
				}
			}
		}
		j, parens, backtick, start, last := i, 0, false, 0, -1
		var subs []span
	scanning:
		for j < n {
			c := t[j]
			switch {
			case backtick:
				if c == '`' {
					backtick = false
					subs, last = append(subs, span{start, j}), j
				}
			case parens > 0:
				switch c {
				case '(':
					parens++
				case ')':
					parens--
					if parens == 0 {
						subs, last = append(subs, span{start, j}), j
					}
				}
			case c == '$' && at(j+1) == '(':
				parens, start = 1, j+2
				j++
			case c == '$' && at(j+1) == '{':
				k := j
				for k < n && t[k] != '}' {
					k++
				}
				p.steps += k - j
				inner := cut(t, j+2, k)
				if x := strings.IndexFunc(inner, func(r rune) bool { return r > 127 || !nameByte(byte(r)) }); x >= 0 {
					inner = inner[:x]
				}
				if strings.Contains(bound, " "+inner+" ") {
					last = k
				}
				j = k
			case c == '$':
				k := j + 1
				for k < n && nameByte(t[k]) {
					k++
				}
				if strings.Contains(bound, " "+t[j+1:k]+" ") {
					last = k - 1
				}
			case c == '`':
				backtick, start = true, j+1
			case strings.IndexByte(" \t;&|()<>{}", c) >= 0:
				break scanning
			}
			j++
		}
		w := cut(t, i, j)
		next := at(j)
		p.steps += len(w) + len(bound) + len(aliasDanger) + len(functionDanger)
		for _, s := range subs {
			inner := cut(t, s.from, s.to)
			arith := s.from >= 2 && t[s.from-2:s.from] == "$(" && strings.HasPrefix(inner, "(")
			p.check(inner, level+1, arith)
			if p.stop() {
				return
			}
		}
		if position && !arithmetic {
			switch {
			case next == ')' && len(subs) == 0:
			case wrapper && strings.HasPrefix(w, "-"):
				wrapperOption = true
			case wrapper && duration.MatchString(w):
			default:
				kept := wrapperOption
				wrapperOption, wrapper = false, false
				if assigned.MatchString(w) {
					nm, value, _ := strings.Cut(w, "=")
					if strings.ContainsAny(value, "$`") {
						bound += nm + " "
					}
					break
				}
				if function {
					function = false
					if dangerous(functionBody(t, j)) {
						functionDanger += w + " "
					}
					position = false
					break
				}
				if slices.Contains(wrappers, w) {
					wrapper = true
					break
				}
				switch w {
				case "function":
					function = true
					i = j
					continue
				case "read", "mapfile", "readarray":
					variableMode = 1
				case "for":
					variableMode = 2
				case "alias":
					alias = true
				}
				k := j
				for k < n && t[k] == ' ' {
					k++
				}
				if cut(t, k, k+2) == "()" && len(subs) == 0 {
					if dangerous(functionBody(t, k+2)) {
						functionDanger += w + " "
					}
					position = false
					break
				}
				dk := baseName(w)
				if dk == "" && len(subs) == 0 && !strings.Contains(w, "$") {
					dk = w
				}
				if strings.Contains(aliasDanger+functionDanger, " "+dk+" ") {
					p.denied = true
					return
				}
				if (len(subs) > 0 || strings.Contains(w, "$")) && last >= 0 && !tailOK(cut(w, last+1-i, len(w))) {
					p.denied = true
					return
				}
				if p.glob(w) {
					p.denied = true
				}
				if p.stop() {
					return
				}
				if kept {
					wrapper = true
				} else {
					position = false
				}
			}
			i = j
			continue
		}
		if alias && strings.Contains(w, "=") {
			nm, r, _ := strings.Cut(w, "=")
			if body.MatchString(r) || strings.ContainsAny(r, "$`") {
				aliasDanger += baseName(nm) + " "
			}
			for {
				head, rest, more := strings.Cut(r, "_")
				p.steps += len(head) + 1
				if candidate(head) || p.glob(head) {
					aliasDanger += baseName(nm) + " "
					break
				}
				if !more || p.steps > maxSteps {
					break
				}
				r = rest
			}
			aliasName = baseName(nm)
		} else if alias && aliasName != "" && (candidate(w) || p.glob(w)) {
			aliasDanger += aliasName + " "
		}
		switch variableMode {
		case 1:
			if !strings.HasPrefix(w, "-") {
				bound += w + " "
			}
		case 2:
			bound += w + " "
			variableMode = 0
		}
		if w == "-v" {
			variableMode = 2
		}
		if len(bound)+len(aliasDanger) > maxGrown {
			p.unsure = true
		}
		if p.unsure {
			return
		}
		i = j
	}
}
