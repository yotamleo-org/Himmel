package envprefix

import (
	"regexp"
	"slices"
	"strings"
)

var (
	ansiEscape  = regexp.MustCompile(`\\[^ntr\\'"abfv]`)
	shellGlob   = regexp.MustCompile(`((^|[^A-Za-z0-9_.-])(bash|sh|zsh|dash|ksh|mksh|source)["']?([ \t]+([-+][^-c \t]*[oO][^c \t]*([ \t]+` + operand + `)+|--(rcfile|init-file)[ \t]+` + operand + `|--[^ \t]*|-[^-c \t]*|\+[^c \t]*))*|(^|` + separator + `)[ \t]*((then|do|else|elif|if|while|until|time|builtin|command|eval|\{|!|[^ \t]+=[^ \t]*)[ \t]+)*\.)[ \t]+([*?\[{(^]|[^#~ \t-][^ \t]*[*?\[{(#^~])`)
	expansions  = regexp.MustCompile(`\$\{[^}]*\}`)
	environment = regexp.MustCompile(`(?s)(declare|typeset|local)[ \t\n\r\f\v]+(.*[ \t\n\r\f\v])?\+[A-Za-z0-9]*x|(^|[^A-Za-z0-9_-])exec[ \t\n\r\f\v]+-|\$\{!|(^|[^A-Za-z0-9_-])export[ \t\n\r\f\v]+-[A-Za-z0-9]*n`)
	clearOption = regexp.MustCompile(`(^|[^A-Za-z0-9_-]|\$[A-Za-z0-9_]+)-([ui]|[ \t\n\r\f\v]|$|-((ignore-environment|unset)[A-Za-z0-9_-]*|(i|ig|ign|igno|ignor|ignore|ignore-|ignore-e|ignore-en|ignore-env|ignore-envi|ignore-envir|ignore-enviro|ignore-environ|ignore-environm|ignore-environme|ignore-environmen|u|un|uns|unse)([^A-Za-z0-9_-]|$)))`)
	startupWord = regexp.MustCompile(`(^|[^A-Za-z0-9_/-])(export|env|exec|read|printf|declare|typeset|readonly|let|eval|unset|BASH_ENV|BASH_FUNC_[A-Za-z0-9_]*|SHELLOPTS|BASHOPTS|extdebug)([^A-Za-z0-9_]|$)|[/-](export|env|exec|read|printf|declare|typeset|readonly|let|eval|unset|BASH_ENV|BASH_FUNC_[A-Za-z0-9_]*|SHELLOPTS|BASHOPTS|extdebug)([^A-Za-z0-9_./-]|$)`)
	writes      = []*regexp.Regexp{
		regexp.MustCompile(`(^|[^A-Za-z0-9_])(BASH_ENV|BASH_FUNC_[A-Za-z0-9_]*|SHELLOPTS|BASHOPTS|extdebug|HIMMEL_CONSOLE_LEG)([^A-Za-z0-9_]|$)`),
		regexp.MustCompile(`(^|[^A-Za-z0-9_])unset[ \t][^;|&\n]*([$` + "`" + `]|-[A-Za-z0-9]*m)`),
		regexp.MustCompile(`(^|[^A-Za-z0-9_])(export|declare|typeset|readonly|local|let)([ \t][^;|&\n]*)?[ \t][^= \t]*[$` + "`" + `][^ \t]*=`),
		regexp.MustCompile(`(^|[^A-Za-z0-9_])printf[ \t]+-v[ \t]*[$` + "`" + `]`),
		regexp.MustCompile(`(^|[^A-Za-z0-9_.-])env([ \t][^;|&\n]*)?[ \t]-(-?i|[A-Za-z0-9]*i|[ \t]|$)`),
		regexp.MustCompile(`(^|[^A-Za-z0-9_.-])env([ \t][^;|&\n]*)?[ \t](-[A-Za-z0-9]*u|--u[A-Za-z0-9-]*)[= \t]*[^ \t]*[$` + "`" + `]`),
	}
	mentionRisk = regexp.MustCompile(`(^|[^A-Za-z0-9_])(env|eval|unset|BASH_ENV|SHELLOPTS|BASHOPTS|setpriv|nix-shell|declare|typeset|local|exec|extdebug)([^A-Za-z0-9_]|$)|BASH_FUNC_|extdebug|IFS\+?=|\$\{!|<<<|export[ \t\n\r\f\v]+-|(nice|timeout|stdbuf|ionice|chrt)[ \t]+-`)
	safeText    = regexp.MustCompile("^[A-Za-z0-9_./=:@%+, \t\n-]*$")
	assignment  = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*\+?=`)
	bare        = strings.NewReplacer("\\\r\n", "", "\\\n", "")
	unquoted    = strings.NewReplacer(`'`, "", `"`, "", `\`, "")
	dollars     = strings.NewReplacer("$((", "", "$(", "", "${", "")
)

const (
	operand   = `("[^"]*"|'[^']*'|[^ \t"']+)+`
	separator = "[;|&(`=\n]"
)

func passes(cmd string, points []chokepoint) bool {
	if strings.Contains(cmd, "<<'") && strings.Contains(cmd, "/tmp/claude-") {
		return false
	}
	var seams []string
	for _, p := range points {
		seams = append(seams, p.seams...)
	}
	slices.Sort(seams)
	seams = slices.Compact(seams)

	stripped := strings.Map(plainSpace, unquoted.Replace(bare.Replace(cmd)))
	forms := []string{stripped, dropExpansions(stripped), dropInner(stripped)}
	if tooManyNames(stripped, len(seams)) || !obfuscationPasses(cmd, seams) {
		return false
	}
	for _, p := range points {
		if !slices.ContainsFunc(forms, func(s string) bool { return strings.Contains(s, p.base) }) {
			continue
		}
		all := strings.Join(forms, "\n")
		if mentionRisk.MatchString(all) || strings.Count(all, "-c") >= 15 || reliefOff(cmd) && clearOption.MatchString(all) {
			return false
		}
		return !slices.ContainsFunc(seams, func(v string) bool { return strings.Contains(all, v) })
	}
	return true
}

func plainSpace(r rune) rune {
	if r == 0x85 || r == 0xa0 || r == 0x1680 || r >= 0x2000 && r <= 0x200b || r == 0x2028 || r == 0x2029 || r == 0x202f || r == 0x205f || r == 0x3000 || r == 0xfeff {
		return ' '
	}
	return r
}

func tooManyNames(s string, seams int) bool {
	if !strings.Contains(s, "unset") && !strings.Contains(s, "export") {
		return strings.Count(s, "=")+seams > maxNames
	}
	words := 1
	for i := range len(s) {
		if strings.IndexByte(" \t\n;&|()<>_=", s[i]) >= 0 {
			words++
		}
	}
	return words > maxNames
}

func dropInner(s string) string {
	for {
		next := expansions.ReplaceAllString(s, "")
		if next == s {
			return s
		}
		s = next
	}
}

func dropExpansions(s string) string {
	var out []byte
	var open []int
	for i := range len(s) {
		switch c := s[i]; {
		case c == '{' && len(out) > 0 && out[len(out)-1] == '$':
			open = append(open, len(out)-1)
			out = append(out, c)
		case c == '}' && len(open) > 0:
			out = out[:open[len(open)-1]]
			open = open[:len(open)-1]
		default:
			out = append(out, c)
		}
	}
	return string(out)
}

func split(s, breaks string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return r == ' ' || r == '\t' || r == '\n' || strings.ContainsRune(breaks, r) })
}

func obfuscationPasses(t string, seams []string) bool {
	obf, pobf := false, false
	for _, w := range split(t, ";|&()<>") {
		if strings.Contains(w, "$'") {
			if strings.Contains(w, "/") || strings.Contains(w, ".sh") || ansiEscape.MatchString(w) {
				obf = true
			}
			continue
		}
		_, rest, found := strings.Cut(w, "scripts/")
		if !found {
			continue
		}
		d := w
		if !strings.Contains(t, "(") && pathWord.MatchString(w) {
			d = strings.ReplaceAll(w, "/.claude/worktrees/", "/")
		}
		if strings.Contains(w, "//") || strings.Contains(d, "/.") || strings.ContainsAny(rest, "$*?[{#^~") {
			obf = true
		}
	}
	for _, w := range split(t, ";|&<>") {
		if _, rest, found := strings.Cut(w, "scripts/"); found && strings.Contains(rest, "(") {
			obf = true
		}
		if !strings.Contains(w, "/") {
			continue
		}
		w = strings.ReplaceAll(strings.ReplaceAll(w, "$(", ""), "${", "")
		if w != "" && (w[0] == '#' || w[0] == '~') {
			w = w[1:]
		}
		if strings.ContainsAny(w, "*?[{(#^~") {
			pobf = true
		}
	}
	if !obf && !pobf && !shellGlob.MatchString(dollars.Replace(t)) {
		return true
	}
	if !ascii(t) {
		return false
	}
	u := unquoted.Replace(t)
	if !obf {
		return !writesSeam(t, u, seams)
	}
	if startupWord.MatchString(t) || environment.MatchString(t) || reliefOff(t) && clearOption.MatchString(t) {
		return false
	}
	return !slices.ContainsFunc(seams, func(v string) bool { return strings.Contains(t, v+"=") || strings.Contains(t, v+"+=") })
}

func ascii(s string) bool {
	for i := range len(s) {
		if s[i] > 0x7f {
			return false
		}
	}
	return true
}

func writesSeam(t, u string, seams []string) bool {
	if environment.MatchString(t) {
		return true
	}
	u += "\n" + dropInner(u) + "\n" + dropExpansions(u)
	if slices.ContainsFunc(writes, func(re *regexp.Regexp) bool { return re.MatchString(u) }) {
		return true
	}
	return slices.ContainsFunc(seams, func(v string) bool { return strings.Contains(u, v) })
}

func reliefOff(t string) bool {
	if !safeText.MatchString(t) {
		return true
	}
	program := ""
	for _, w := range split(t, "") {
		if strings.EqualFold(w[strings.LastIndexByte(w, '/')+1:], "env") {
			return true
		}
		if program != "" {
			continue
		}
		if assignment.MatchString(w) {
			return true
		}
		program = w
	}
	switch program {
	case "grep", "diff", "ls", "cat", "head", "tail", "wc", "stat", "file", "cut", "uniq", "cmp", "basename", "dirname", "realpath", "readlink", "echo", "printf":
		return false
	}
	return true
}
