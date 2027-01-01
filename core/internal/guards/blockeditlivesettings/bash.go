package blockeditlivesettings

import (
	"slices"
	"strings"

	"himmel/core/internal/shell"
)

var (
	separateBreaks  = strings.NewReplacer(";", " ; ", "&", " ; ", "|", " ; ")
	splitAtBreaks   = strings.NewReplacer(";", " ", "&", " ", "|", " ", "<", " ", ">", " ")
	splitNotAtPipes = strings.NewReplacer(";", " ", "&", " ", "<", " ", ">", " ")
)

type word struct {
	shell.Token
	low string
}

type command struct {
	tok   bool
	ansi  bool
	w     []word
	seps  []string
	depth string

	lowered  string
	heredocs bool
	ansiWord bool
	norm     string
	low      string
	noParser bool

	openTarget bool

	dots, flip bool

	nestedPrimary string
	bases         []string
	basesUnknown  string
	basesRead     bool

	settings  bool
	writes    bool
	ghWrite   bool
	dests     []string
	destsDone bool

	climbDest, linkDest, t3Dest, registryDest, agyDest, harnessDest, variantDest bool

	treeDest string
	checked  map[string]bool
	variants map[string]bool
}

func (g *guard) judge() {
	if i := strings.Index(g.cwd, "/.claude/worktrees/"); i >= 0 {
		g.nestedPrimary = g.cwd[:i]
	}
	g.withoutBodies()
	g.readBases()
	if g.tool == bash {
		g.readWords()
		if g.tok {
			if anyCd(g.lowered) {
				g.findBases()
			}
			g.depth = g.env("HIMMEL_LSB_DEPTH")
			if g.depth == "" || strings.Trim(g.depth, "0123456789") != "" {
				g.depth = "0"
			}
			g.judgeBodies()
		}
	}
	g.normalize()
	g.foldCommand()

	host := g.readHostText()
	text := g.low
	if host.ok && host.gh {
		text = host.low
	} else if host.ok && host.onlyText {
		text = host.vouched
	}
	g.settings = strings.Contains(text, "settings.json") || strings.Contains(text, "settings.local.json")
	ansi := g.hidesInANSI()
	if ansi {
		g.settings = true
	}
	g.writes = g.hasWriteVerb(g.low, g.norm)
	folderDest := g.writes && g.mentionsFolder(g.low)

	g.checkOperands()
	g.checkVariants()
	braceDest := g.braceDestination(folderDest)

	if g.homeAndWrite(g.lower(g.cmd)) && !g.bypassed() && !g.pythonWritesScratch(g.cmd) {
		g.denyCommand(homeReason)
		g.refuse()
	}

	g.t3Dest = g.t3Dest || g.mentionsT3Settings(g.low)
	g.t3Dest = g.t3Dest || g.writes && g.mentionsT3Folder(g.low)
	if !g.registryDest {
		text = g.low
		if host.ok {
			text = host.low
		}
		g.registryDest = g.mentionsRegistry(text)
	}
	g.agyDest = g.agyDest || g.mentionsAgy(g.low) || g.agyCommand()
	g.harnessDest = g.harnessDest || g.mentionsHarnesses(g.low) || g.standsInHarnesses()

	fenced := g.t3Dest || g.registryDest || g.agyDest || g.harnessDest
	named := g.climbDest || g.linkDest || braceDest || g.variantDest || fenced
	if !g.settings && !folderDest && !named {
		g.allow()
	}
	g.resolveRepo()
	if !g.repo.isPrimary && !ansi && !named && !g.changesFolder(g.low, g.norm) && !g.climbs(g.low) &&
		!g.mentionsLiveRoot(g.low) && g.repo.primaryRoot != "" {
		g.allow()
	}

	if g.tok && folderDest && !named && !g.settings && g.onlyReads() {
		g.allow()
	}
	if g.settings || g.variantDest || fenced {
		if g.tok && g.onlyReads() || !g.tok && g.readsByText(g.low) {
			g.allow()
		}
		if g.pythonReads(g.cmd) || g.pythonWritesScratch(g.cmd) {
			g.allow()
		}
	}
	if g.bypassed() {
		g.allow()
	}
	what := "a " + g.tool + " command"
	switch {
	case g.registryDest:
		g.registryMessage(what, g.cmd)
	case g.agyDest:
		g.agyMessage(what, g.cmd)
	case g.t3Dest:
		g.t3Message(what, g.cmd)
	case g.harnessDest:
		g.harnessMessage(what, g.cmd)
	case !g.settings && g.variantDest:
		g.denyCommand(variantReason)
		g.sayOperand()
	case g.settings:
		g.denyCommand(mentionReason)
		g.sayOperand()
	default:
		g.denyCommand(folderReason)
		g.sayOperand()
	}
	g.refuse()
}

func (g *guard) readWords() {
	g.lowered = lowerASCII(g.cmd)
	low, ok := shell.Tokenize(g.lowered)
	g.heredocs, g.ansiWord = low.Heredoc, low.ANSIC
	if !ok {
		return
	}
	st, ok := shell.Tokenize(g.cmd)
	g.heredocs, g.ansiWord = st.Heredoc, st.ANSIC
	if !ok || st.Heredoc || len(st.Words) != len(low.Words) || len(st.Separators) != len(low.Separators) {
		return
	}
	g.seps = st.Separators
	g.w = make([]word, len(st.Words))
	for i, t := range st.Words {
		g.w[i] = word{t, low.Words[i].Text}
	}
	g.tok, g.ansi = !st.ANSIC, st.ANSIC
	for i, w := range g.w {
		if !g.tok {
			break
		}
		if g.seps[w.Segment] == "(" && (i+1 == len(g.w) || g.w[i+1].Segment != w.Segment) &&
			w.Text != "!" && w.Text != "" && in(w.Text[len(w.Text)-1], "@+!?*") {
			g.tok = false
		}
	}
}

func (g *guard) normalize() {
	if g.tool == powerShell {
		s := strings.ReplaceAll(g.cmd, "`\r\n", "")
		s = strings.ReplaceAll(s, "`\n", "")
		g.norm = drop(strings.ReplaceAll(s, `\`, "/"), "\"'`")
	} else {
		s := strings.ReplaceAll(g.cmd, "\\\r\n", "")
		s = strings.ReplaceAll(s, "\\\n", "")
		if strings.Contains(s, `$"`) {
			var lines []string
			for line := range strings.SplitSeq(s, "\n") {
				if strings.Contains(line, `$"`) {
					lines = append(lines, strings.ReplaceAll(line, `$"`, `"`))
				}
			}
			s += "\n" + strings.Join(lines, "\n")
		}
		g.norm = drop(s, `"'\`)
	}
	g.norm = chomp(g.norm)
	for {
		if strings.Contains(g.norm, "//") {
			g.norm = strings.ReplaceAll(g.norm, "//", "/")
		} else if strings.Contains(g.norm, "/./") {
			g.norm = strings.ReplaceAll(g.norm, "/./", "/")
		} else {
			break
		}
	}
	g.low = chomp(g.lower(g.norm))
}

func (g *guard) foldCommand() {
	options := strings.ReplaceAll(g.low, "_", "")
	g.dots = g.match(optionWordRE, options)
	for _, name := range []string{"dotglob", "globdots", "globignore", "setopt", "shopt", "emulate", "options["} {
		g.dots = g.dots || strings.Contains(options, name)
	}
	flipped := ""
	_, inner, substitutes := strings.Cut(g.lowered, "$(")
	if g.tool == bash && (g.match(zshNameRE, g.low) || substitutes && anyOf(inner, `'"\`)) && !g.heredocs && !g.ansiWord {
		if u := g.unquote(g.lowered); g.match(zshNameRE, u) {
			if folded := g.foldNames(u, folding{unquoted: true}); folded != u {
				g.tok, g.flip, flipped = false, true, folded
			}
		}
	}
	changed := !g.tok
	if g.tok {
		for i, w := range g.w {
			if w.Globs || w.Expands {
				g.w[i].low = g.foldNames(w.low, folding{expandOnly: !w.Globs})
				changed = changed || g.w[i].low != w.low
			}
		}
	}
	if changed {
		own, bodies, ok := "", "", false
		if !g.tok && g.tool == bash {
			own, bodies, ok = g.splitBodies(g.low, g.cmd)
		}
		if ok {
			g.low = pasteLines(g.foldNames(bodies, folding{main: true}), g.foldNames(own, folding{}))
		} else {
			g.low = g.foldNames(g.low, folding{})
		}
	}
	if g.flip {
		g.low += "\n" + flipped
	}
}

func (g *guard) hidesInANSI() bool {
	joined := strings.ReplaceAll(strings.ReplaceAll(g.cmd, "\\\r\n", ""), "\\\n", "")
	if !strings.Contains(joined, "$'") || !strings.Contains(g.low, "settings") && !strings.Contains(g.low, "claude") {
		return false
	}
	if joined != g.cmd || !g.tok && !g.ansi || ansiInBraces(g.cmd) {
		return true
	}
	if g.runsNoShell() {
		return !g.tok && !g.plainANSIWords(joined)
	}
	return !g.tok || !g.ansiEndsPatterns()
}

func (g *guard) braceDestination(folderDest bool) bool {
	if !g.hasBraceGroup(g.norm) {
		return false
	}
	if g.settings {
		return true
	}
	if g.writes && (folderDest || g.nestedPrimary != "") {
		if !g.tok {
			return true
		}
		for _, w := range g.w {
			if w.Globs && g.hasBraceGroup(w.Text) &&
				(g.braceClimbs(w.Text) || strings.Contains(w.Text, "/") && strings.Contains(shortDir(w.Text), "{")) {
				return true
			}
		}
		return false
	}
	if g.writes || g.nestedPrimary == "" {
		return false
	}
	if g.tok {
		return slices.ContainsFunc(g.w, func(w word) bool { return w.Globs && g.braceClimbs(w.Text) })
	}
	return slices.ContainsFunc(words(g.norm), g.braceClimbs)
}

func (g *guard) sayOperand() {
	low, list := words(g.low), words(g.norm)
	usual := func(c string) bool {
		return !g.lowerLetter(c) && !isDigit(c) && !strings.Contains("_.-", c)
	}
	for i, w := range low {
		if !strings.Contains(w, "settings.json") && !strings.Contains(w, "settings.local.json") &&
			!strings.HasSuffix(w, claudeFolder) && !g.followed(w, claudeFolder, usual) {
			continue
		}
		if len(low) == len(list) {
			w = list[i]
		}
		g.say("matched operand: ", g.chars(w, 160), "\n")
		return
	}
	if g.treeDest != "" {
		g.say("matched operand: ", g.chars(g.treeDest, 160), "\n")
	}
}
