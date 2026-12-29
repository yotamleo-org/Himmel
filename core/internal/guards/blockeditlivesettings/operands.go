package blockeditlivesettings

import (
	"strings"
)

const maxBases = 16

func anyCd(s string) bool {
	return strings.Contains(s, "cd") || strings.Contains(s, "pushd") || strings.Contains(s, "popd")
}

func (g *guard) readBases() {
	g.basesUnknown = g.env("HIMMEL_LSB_CDUNK")
	if g.basesUnknown == "" {
		g.basesUnknown = "0"
	}
	for line := range strings.SplitSeq(g.env("HIMMEL_LSB_CDB"), "\n") {
		if line != "" {
			g.bases = append(g.bases, line)
		}
	}
}

func (g *guard) addBase(to string) {
	if strings.Contains("/"+to+"/", "/../") {
		g.basesUnknown = "1"
		return
	}
	to = g.expandHome(to)
	if g.absolute(to) {
		g.bases = append(g.bases, to)
	} else {
		known := g.bases
		g.bases = append(g.bases, g.cwd+"/"+to)
		for _, b := range known {
			g.bases = append(g.bases, b+"/"+to)
		}
	}
	if len(g.bases) > maxBases {
		g.basesUnknown = "1"
	}
}

func (g *guard) findBases() {
	g.basesRead = true
	if g.env("CDPATH") != "" || strings.Contains(drop(g.cmd, `"'\`), "CDPATH") {
		g.basesUnknown = "1"
	}
	type item struct {
		text              string
		segment           int
		unclear, redirect bool
	}
	var list []item
	if g.tok {
		for _, w := range g.w {
			list = append(list, item{w.Text, w.Segment, !w.plain(), w.Redirect != ""})
		}
	} else {
		segment := 0
		for _, w := range words(separateBreaks.Replace(g.norm)) {
			if w == ";" {
				segment++
				continue
			}
			list = append(list, item{w, segment, anyOf(w, "$`*?[{"), false})
		}
	}
	for i, w := range list {
		switch w.text {
		case "popd":
			g.basesUnknown = "1"
		case "cd", "pushd":
			to := "~"
			if g.tok && oneOf(g.seps[w.segment], "$(", "`", "<(", ">(") {
				to, g.basesUnknown = "", "1"
			}
			for j := i + 1; to != "" && j < len(list) && list[j].segment == w.segment; j++ {
				next := list[j]
				if next.redirect || strings.HasPrefix(next.text, "-") && next.text != "-" {
					continue
				}
				to = next.text
				if to == "-" || next.unclear {
					to, g.basesUnknown = "", "1"
				}
				break
			}
			if to != "" {
				g.addBase(to)
			}
		}
		if g.basesUnknown != "0" {
			return
		}
	}
}

func (g *guard) checkPlace(w string) {
	if !strings.Contains(w, "\n") {
		if g.checked[w] {
			return
		}
		if g.checked == nil {
			g.checked = map[string]bool{}
		}
		g.checked[w] = true
	}
	switch g.checkFolderTarget(w).kind {
	case allowed, unknown:
		return
	case deniedRegistry:
		g.registryDest = true
	case deniedAgy:
		g.agyDest = true
	case deniedHarness:
		g.harnessDest = true
	case deniedT3:
		g.t3Dest = true
	}
	g.linkDest = true
}

func (g *guard) checkOperand(w string) {
	if w == "" {
		return
	}
	if g.nestedPrimary != "" && strings.Contains(w, "..") {
		to := g.lexResolve(g.cwd, w) + "/"
		if strings.HasPrefix(to, g.nestedPrimary+"/.claude/") && !strings.HasPrefix(to, g.nestedPrimary+"/.claude/worktrees/") {
			g.climbDest = true
		}
	}
	path := w
	if !g.absolute(path) {
		path = g.cwd + "/" + path
	}
	if g.exists(path) || g.isLink(path) {
		g.checkPlace(w)
		return
	}
	parent := shortDir(path)
	if !strings.Contains(lowerASCII(path), "sessions/") {
		if !oneOf(lowerASCII(base(path)), "settings.json", "settings.local.json") {
			return
		}
		if parent == "" {
			parent = "/"
		}
	}
	if g.exists(parent) {
		g.checkPlace(w)
	}
}

func (g *guard) checkWritten(w string) {
	g.checkOperand(w)
	to := ""
	switch {
	case strings.HasPrefix(w, "of="):
		to = w[3:]
	case star("--t*=*", w):
		if strings.HasPrefix("--target-directory", before(w, "=")) {
			to = after(w, "=")
		}
	case strings.HasPrefix(w, "--"):
	default:
		if rest, ok := afterT(w); ok {
			to = rest
		}
	}
	g.checkOperand(to)
}

func (g *guard) checkOperands() {
	switch {
	case g.tok:
		for _, w := range g.w {
			if g.writes || strings.Contains(w.Redirect, ">") {
				g.checkWritten(w.Text)
			}
		}
	case g.writes || strings.Contains(g.norm, ">"):
		for _, w := range words(g.norm) {
			g.checkWritten(w)
		}
	}
	if g.ghWrite {
		g.checkOperand(".")
	}
	if !g.writes {
		for _, w := range g.dests {
			g.checkWritten(w)
		}
	}
}

func (g *guard) checkBoth(w string) {
	g.checkOperand(w)
	if strings.Contains("/"+w+"/", "/../") {
		g.checkOperand(g.lexResolve(g.cwd, w))
	}
}

func (g *guard) probe(check func()) bool {
	old := g.linkDest
	g.linkDest = false
	check()
	hit := g.linkDest
	g.linkDest = old
	return hit
}

func (g *guard) checkVariant(w string, globs, reads bool) {
	if g.variantDest {
		return
	}
	dir, leaf := ".", w
	if i := strings.LastIndexByte(w, '/'); i >= 0 {
		dir, leaf = w[:i], w[i+1:]
		if dir == "" {
			dir = "/"
		}
	}
	names := g.settingsNames(leaf, globs)
	if len(names) == 0 {
		return
	}
	if !strings.Contains(w, "\n") {
		key := w + "|"
		if globs {
			key += "g"
		}
		if reads {
			key += "r"
		}
		if g.variants[key] {
			return
		}
		if g.variants == nil {
			g.variants = map[string]bool{}
		}
		g.variants[key] = true
	}
	dir = g.expandHome(g.foldNames(dir, folding{}))
	for _, name := range names {
		path := strings.TrimSuffix(dir, "/") + "/" + name
		if g.probe(func() {
			g.checkBoth(path)
			if g.absolute(dir) || reads {
				return
			}
			if g.basesUnknown != "0" {
				g.linkDest = true
			}
			for _, b := range g.bases {
				g.checkBoth(b + "/" + path)
			}
		}) {
			g.variantDest = true
		}
	}
}

func (g *guard) checkVariants() {
	type operand struct {
		text    string
		globs   bool
		segment int
	}
	var list []operand
	reads := map[int]bool{}
	if g.tok {
		seen := map[int]bool{}
		for _, w := range g.w {
			list = append(list, operand{w.Text, w.Globs, w.Segment})
			if !seen[w.Segment] && w.Redirect == "" && !w.Assignment {
				seen[w.Segment] = true
				reads[w.Segment] = w.plain() && oneOf(w.low, "ls", "cat", "head", "tail", "grep", "wc", "diff", "cut")
			}
		}
	} else {
		for _, w := range words(g.norm) {
			list = append(list, operand{text: w, globs: true})
		}
	}
	if !g.basesRead && anyCd(g.low) {
		g.findBases()
	}
	for i, w := range list {
		g.checkVariant(w.text, w.globs, g.tok && g.w[i].Redirect == "" && reads[w.segment])
		if g.tok {
			continue
		}
		breaks := splitAtBreaks
		if strings.Contains(w.text, "(") {
			breaks = splitNotAtPipes
		}
		if parted := breaks.Replace(w.text); parted != w.text {
			for _, part := range words(parted) {
				g.checkVariant(part, true, false)
			}
		}
	}
	if !g.writes {
		return
	}
	for i, w := range list {
		if oneOf(base(w.text), "cp", "rsync") {
			texts := make([]string, len(list))
			for j, o := range list {
				texts[j] = o.text
			}
			g.checkTreeCopy(texts, i)
		}
	}
}

func (g *guard) checkTreeCopy(list []string, verb int) {
	to, next := "", false
	var from []string
scan:
	for i := verb + 1; i < len(list); i++ {
		w, last := list[i], false
		if g.tok {
			if g.w[i].Segment != g.w[verb].Segment {
				break
			}
			if g.w[i].Redirect != "" {
				continue
			}
		} else {
			switch {
			case oneOf(w, ";", "&", "&&", "|", "||", "|&"):
				break scan
			case anyOf(w, "<>"):
				continue
			case w != "" && in(w[len(w)-1], ";&|"):
				w, last = w[:len(w)-1], true
			}
		}
		switch {
		case next:
			to, next = w, false
		case w == "":
		case strings.HasPrefix(w, "--target-directory="):
			to = after(w, "=")
		case w == "--target-directory":
			next = true
		case strings.HasPrefix(w, "-"):
			if base(list[verb]) == "cp" && len(w) > 1 && w[1] != '-' {
				if rest, ok := afterT(w); ok && rest == "" {
					next = true
				} else if ok {
					to = rest
				}
			}
		default:
			from = append(from, w)
		}
		if last {
			break
		}
	}
	if to == "" && len(from) > 0 {
		to, from = from[len(from)-1], from[:len(from)-1]
	}
	if to == "" {
		return
	}
	for _, w := range from {
		dir := g.expandHome(w)
		if !g.absolute(dir) {
			dir = g.cwd + "/" + dir
		}
		if !g.isDir(dir) || !g.exists(dir+"/.claude/settings.json") && !g.exists(dir+"/.claude/settings.local.json") {
			continue
		}
		if g.probe(func() { g.checkOperand(strings.TrimSuffix(g.expandHome(to), "/") + "/.claude/settings.json") }) {
			g.variantDest, g.treeDest = true, to
		}
		return
	}
}
