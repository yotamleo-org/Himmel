package maincheckout

import (
	"runtime"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/shell"
)

func (g *guard) matches(p *shell.ERE, s string) bool { return p.Match(shell.Locale{UTF8: g.utf8}, s) }

// bareInBrackets drops the backslashes the script needs in `[[ =~ ]]`, which
// Bash takes off inside a bracket list before it compiles the pattern.
var bareInBrackets = strings.NewReplacer(`\&`, `&`, `\|`, `|`, `\(`, `(`, `\)`, `)`)

var (
	keywordPat     = shell.NewERE(keywordRE)
	maskablePat    = shell.NewERE(maskableRE)
	armVerbPat     = shell.NewERE(armVerbRE)
	wrapPat        = shell.NewERE(wrapRE)
	extractPat     = shell.NewERE(extractRE)
	homeAssignPat  = shell.NewERE(homeAssignRE)
	homeSplitPat   = shell.NewERE(`(^|[^A-Za-z0-9_$])H` + homeSubstRE + `O` + homeSubstRE + `M` + homeSubstRE + `E` + homeSubstRE + `[+]?=`)
	gitMessagePat  = shell.NewERE(gitMessageRE)
	caseWordPat    = shell.NewERE(caseWordRE)
	assignTailPat  = shell.NewERE(assignTailRE)
	assignWordPat  = shell.NewERE(assignWordRE)
	plainAssignPat = shell.NewERE(plainAssRE)
	mutWordPat     = shell.NewERE(bareInBrackets.Replace(mutWordRE))
	holdKeyPat     = shell.NewERE(holdKeyRE)
	oneCdPat       = shell.NewERE(oneCdRE)
	arithOpenPat   = shell.NewERE(arithOpenRE)
	hereWordPat    = shell.NewERE(hereWordRE)
	timeFormatPat  = shell.NewERE(timeFormatRE)
	nameOrTimePat  = shell.NewERE(nameOrTimeRE)
	forNamePat     = shell.NewERE(forNameRE)
	newBranchPat   = shell.NewERE(newBranchRE)
	guestExecPat   = shell.NewERE(guestExecRE)
	guestArgsPat   = shell.NewERE(guestExecArgsRE)
	armSedPat      = shell.NewERE(armSedRE)
	armEvalPat     = shell.NewERE(armEvalRE)
	armShellPat    = shell.NewERE(armShellRE)
	armInstallPat  = shell.NewERE(armInstallRE)
	armDdPat       = shell.NewERE(armDdRE)
	armCpPat       = shell.NewERE(armCpRE)
	armRmPat       = shell.NewERE(armRmRE)
	armTarPat      = shell.NewERE(armTarRE)
	armTeePat      = shell.NewERE(armTeeRE)
	armLnPat       = shell.NewERE(armLnRE)
	armGitPat      = shell.NewERE(armGitRE)
	armPSWriterPat = shell.NewERE(armPSWriterRE)
)

type alternatives struct {
	exact map[string]bool
	stars [][]string
}

func newAlternatives(list string) *alternatives {
	a := &alternatives{exact: map[string]bool{}}
	var parts []string
	var lit strings.Builder
	end := func() {
		if len(parts) == 0 {
			a.exact[lit.String()] = true
		} else {
			a.stars = append(a.stars, append(parts, lit.String()))
		}
		parts = nil
		lit.Reset()
	}
	list = strings.ReplaceAll(list, "\\\n", "")
	var quote byte
	for i := 0; i < len(list); i++ {
		c := list[i]
		switch {
		case quote != 0:
			if c == quote {
				quote = 0
			} else {
				lit.WriteByte(c)
			}
		case c == '\'' || c == '"':
			quote = c
		case c == '|':
			end()
		case c == '*':
			parts = append(parts, lit.String())
			lit.Reset()
		case c != ' ':
			lit.WriteByte(c)
		}
	}
	end()
	return a
}

func (a *alternatives) has(s string) bool {
	if a.exact[s] {
		return true
	}
	for _, parts := range a.stars {
		if starMatch(parts, s) {
			return true
		}
	}
	return false
}

func starMatch(parts []string, s string) bool {
	first, last := parts[0], parts[len(parts)-1]
	if len(s) < len(first)+len(last) || !strings.HasPrefix(s, first) || !strings.HasSuffix(s, last) {
		return false
	}
	s = s[len(first) : len(s)-len(last)]
	for _, p := range parts[1 : len(parts)-1] {
		_, rest, ok := strings.Cut(s, p)
		if !ok {
			return false
		}
		s = rest
	}
	return true
}

var (
	keywordSet      = newAlternatives(keywordCase)
	leadSet         = newAlternatives(leadCase)
	prefixSet       = newAlternatives(prefixCase)
	mutVerbSet      = newAlternatives(mutVerbCase)
	mutFindSet      = newAlternatives(mutFindCase)
	bodySet         = newAlternatives(bodyCase)
	bodySkipSet     = newAlternatives(bodySkip)
	installValueSet = newAlternatives(installValueCase)
	rsyncValueSet   = newAlternatives(rsyncValueCase)
	repointKeySet   = newAlternatives(repointKeyCase)
	safeConfigSet   = newAlternatives(safeConfigCase)
	pagerSet        = newAlternatives(pagerCase)
	pagerSwitchSet  = newAlternatives(pagerSwitchCase)
	envProgramSet   = newAlternatives(envProgramCase)
	gitReadSet      = newAlternatives(gitReadCase)
	tagReadSet      = newAlternatives(tagReadCase)
	branchWriteSet  = newAlternatives(branchWriteCase)
	branchReadSet   = newAlternatives(branchReadCase)
	configReadSet   = newAlternatives(configReadCase)
	configSetSet    = newAlternatives(configSetCase)
	configSkipSet   = newAlternatives(configSkipCase)
	pullFlagSet     = newAlternatives(pullFlagCase)
	xargsSafeSet    = newAlternatives(xargsSafeCase)
	gitValueSet     = newAlternatives(gitValueCase)
	tarNameSet      = newAlternatives(tarNameCase)
	tarFlagSet      = newAlternatives(tarFlagCase)
	sinkSet         = newAlternatives(sinkCase)
	secretNoSet     = newAlternatives(secretNoCase)
	secretSet       = newAlternatives(secretNameCase + `|` + secretMoreCase + `|` + secretExtCase)
	extractNoSet    = newAlternatives(extractNoCase)
	moduleSet       = newAlternatives(moduleCase)
	flatStopSet     = newAlternatives(flatStopCase)
	retrySet        = newAlternatives(retryCase)
	tempSet         = newAlternatives(tempCase1 + `|` + tempCase2 + `|` + tempCase3 + `|` + tempCase4 + `|` + tempCase5 + `|` + tempCase6)
	nullSet         = newAlternatives(tempCase1)
)

func (g *guard) ch(s string, i int) string {
	if i < 0 || i >= len(s) {
		return ""
	}
	if s[i] < utf8.RuneSelf || !g.utf8 {
		return s[i : i+1]
	}
	_, n := utf8.DecodeRuneInString(s[i:])
	return s[i : i+n]
}

func (g *guard) chars(s string, i, n int) string {
	j := i
	for ; n > 0 && j < len(s); n-- {
		j += len(g.ch(s, j))
	}
	return from(s, i)[:j-min(i, len(s))]
}

func (g *guard) lastChar(s string) string {
	if s == "" {
		return ""
	}
	if !g.utf8 || s[len(s)-1] < utf8.RuneSelf {
		return s[len(s)-1:]
	}
	_, n := utf8.DecodeLastRuneInString(s)
	return s[len(s)-n:]
}

func from(s string, i int) string {
	if i >= len(s) {
		return ""
	}
	return s[i:]
}

func between(s string, i, n int) string {
	s = from(s, i)
	if n < len(s) {
		return s[:n]
	}
	return s
}

func at(s string, i int) byte {
	if i < 0 || i >= len(s) {
		return 0
	}
	return s[i]
}

func (g *guard) isSpace(c string) bool {
	switch {
	case len(c) == 1:
		return c == " " || c >= "\t" && c <= "\r"
	case c == "" || !g.utf8:
		return false
	}
	r, _ := utf8.DecodeRuneInString(c)
	switch r {
	case 0x1680, 0x2028, 0x2029, 0x205f, 0x3000:
		return true
	case 0xa0, 0x2007, 0x202f:
		return runtime.GOOS == "darwin"
	}
	return r >= 0x2000 && r <= 0x200a
}

// letter tells whether c is in the glob range [A-Za-z]. A shell that sorts by
// language puts accented letters there too.
func (g *guard) letter(c string) bool {
	if len(c) == 1 {
		return c >= "a" && c <= "z" || c >= "A" && c <= "Z"
	}
	return c != "" && g.collates && collatedLetter(c)
}

func (g *guard) nameStart(c string) bool { return c == "_" || g.letter(c) }

func (g *guard) nameChar(c string) bool { return g.nameStart(c) || digit(c) }

func digit(c string) bool { return len(c) == 1 && c >= "0" && c <= "9" }

func octal(c string) bool { return len(c) == 1 && c >= "0" && c <= "7" }

func hexDigit(c string) bool {
	return digit(c) || len(c) == 1 && (c >= "a" && c <= "f" || c >= "A" && c <= "F")
}

func (g *guard) onlyChars(s, set string) bool {
	for i := 0; i < len(s); {
		c := g.ch(s, i)
		if !g.letter(c) && !digit(c) && !strings.Contains(set, c) {
			return false
		}
		i += len(c)
	}
	return true
}

func (g *guard) nonblank(s string) bool {
	for i := 0; i < len(s); i++ {
		if !(s[i] == ' ' || s[i] >= '\t' && s[i] <= '\r') {
			return true
		}
	}
	return false
}

func (g *guard) hasNonSpace(s string) bool { return g.trimLeft(s) != "" }

func (g *guard) trimLeft(s string) string {
	for s != "" {
		c := g.ch(s, 0)
		if !g.isSpace(c) {
			break
		}
		s = s[len(c):]
	}
	return s
}

func (g *guard) trimRight(s string) string {
	for s != "" {
		c := g.lastChar(s)
		if !g.isSpace(c) {
			break
		}
		s = s[:len(s)-len(c)]
	}
	return s
}

func (g *guard) firstWord(s string) string {
	for i := 0; i < len(s); {
		c := g.ch(s, i)
		if g.isSpace(c) {
			return s[:i]
		}
		i += len(c)
	}
	return s
}

func chomp(s string) string { return strings.TrimRight(s, "\n") }

func lines(s string) []string {
	if s == "" {
		return nil
	}
	return strings.Split(strings.TrimSuffix(s, "\n"), "\n")
}

func lowerASCII(s string) string {
	for i := 0; i < len(s); i++ {
		if s[i] >= 'A' && s[i] <= 'Z' {
			b := []byte(s)
			for ; i < len(b); i++ {
				if b[i] >= 'A' && b[i] <= 'Z' {
					b[i] += 'a' - 'A'
				}
			}
			return string(b)
		}
	}
	return s
}

func (g *guard) lowerLocale(s string) string {
	if !g.utf8 {
		return lowerASCII(s)
	}
	return strings.ToLower(s)
}

func before(s, sep string) string { b, _, _ := strings.Cut(s, sep); return b }

func after(s, sep string) string {
	if _, a, ok := strings.Cut(s, sep); ok {
		return a
	}
	return s
}

func base(s string) string { return s[strings.LastIndexByte(s, '/')+1:] }

func shortDir(s string) string {
	if i := strings.LastIndexByte(s, '/'); i >= 0 {
		return s[:i]
	}
	return s
}

func drop(s, set string) string {
	if !strings.ContainsAny(s, set) {
		return s
	}
	b := make([]byte, 0, len(s))
	for i := range len(s) {
		if strings.IndexByte(set, s[i]) < 0 {
			b = append(b, s[i])
		}
	}
	return string(b)
}

func (g *guard) absolute(s string) bool { return at(s, 0) == '/' || g.drive(s) }

func (g *guard) drive(s string) bool {
	n := len(g.ch(s, 0))
	return g.letter(g.ch(s, 0)) && at(s, n) == ':' && (at(s, n+1) == '/' || at(s, n+1) == '\\')
}

func anyOf(s, set string) bool { return strings.ContainsAny(s, set) }

func dynamic(s string) bool { return anyOf(s, "$`") }

func (g *guard) assignment(s string) bool {
	c := g.ch(s, 0)
	return g.nameStart(c) && strings.Contains(s[len(c):], "=")
}

func oneOf(s string, list ...string) bool {
	for _, x := range list {
		if s == x {
			return true
		}
	}
	return false
}
