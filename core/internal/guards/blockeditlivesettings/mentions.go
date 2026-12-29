package blockeditlivesettings

import (
	"strings"

	"himmel/core/internal/shell"
)

func (g *guard) climbs(s string) bool { return g.match(traversalRE, s) }

func (g *guard) matchLine(p *shell.ERE, s string) bool {
	for line := range strings.SplitSeq(s, "\n") {
		if g.match(p, line) {
			return true
		}
	}
	return false
}

func slashed(c string) string {
	return drop(strings.ReplaceAll(c, `\`, "/"), `"'`)
}

func (g *guard) agyArtifact(path string) bool {
	path = g.lower(path)
	return anyStar(path, "*/userdata/providers/antigravity/*/antigravity-acp/brain", "*/userdata/providers/antigravity/*/antigravity-acp/brain/*")
}

func (g *guard) ownWorktrees() string {
	if g.own == nil {
		own := g.findOwnWorktrees()
		g.own = &own
	}
	return *g.own
}

func (g *guard) findOwnWorktrees() string {
	folder := strings.TrimSuffix(g.env("HIMMEL_ANTIGRAVITY_ARTIFACT_DIR"), "/")
	if !strings.HasPrefix(folder, "/") {
		return ""
	}
	real, ok := g.canon(folder)
	if !ok || real != folder || strings.HasSuffix(real, "/") || !star("*/userdata/providers/antigravity/*/antigravity-acp/brain/*", real) {
		return ""
	}
	if strings.Contains(real[strings.LastIndex(real, "/brain/")+len("/brain/"):], "/") {
		return ""
	}
	acp := real[:strings.LastIndex(real, "/brain/")]
	if base(acp) != "antigravity-acp" {
		return ""
	}
	folder = shortDir(acp)
	digits := "0123456789abcdef"
	if g.loc.Collated {
		digits += "ABCDE"
	}
	if hex := base(folder); strings.Trim(hex, digits) != "" || len(hex) != 64 {
		return ""
	}
	if !g.isOn(g.fencePaths().agy, shortDir(folder)) {
		return ""
	}
	return acp + "/worktrees"
}

func (g *guard) inOwnWorktree(real, written string) bool {
	own := g.ownWorktrees()
	if own == "" || strings.Contains(written+"/", "/../") {
		return false
	}
	rest, ok := strings.CutPrefix(g.lower(real), g.lower(own)+"/")
	return ok && g.match(agyConversationRE, before(rest, "/"))
}

func (g *guard) stripOwnWorktrees(text string) string {
	if g.ownWorktrees() == "" {
		return text
	}
	prefix := g.lower(g.ownWorktrees()) + "/"
	var out strings.Builder
	for {
		head, rest, ok := strings.Cut(text, prefix)
		if !ok {
			return out.String() + text
		}
		out.WriteString(head)
		text = rest
		if len(rest) >= 36 && g.match(agyConversationRE, rest[:36]) {
			tail := rest[36:]
			if i := strings.IndexFunc(tail, func(r rune) bool { return g.loc.IsSpace(r) || strings.ContainsRune(";|&<>()", r) }); i >= 0 {
				tail = tail[:i]
			}
			if !strings.Contains(tail+"/", "/../") && (len(rest) == 36 || in(rest[36], "/ \t;|&<>()")) {
				out.WriteString("__own_worktree__")
				text = rest[36:]
				continue
			}
		}
		out.WriteString(prefix)
	}
}

func (g *guard) dropT3Worktrees(text string) string {
	if g.climbs(text) {
		return text
	}
	var out strings.Builder
	for {
		m := g.find(t3WorktreeRE, text)
		if m == nil {
			return out.String() + text
		}
		out.WriteString(before(text, m[0]))
		text = after(text, m[0])
		tail := m[1]
		first := g.ch(tail, 0)
		if tail == "" || first != "_" && !isDigit(first) && !g.lowerLetter(first) || anyOf(tail, "$`*?[{") {
			out.WriteString(m[0])
		} else {
			out.WriteString("t3-worktree/" + tail)
		}
	}
}

func (g *guard) namesT3Data(text string) bool {
	if g.match(t3DirRE, text) || strings.Contains(text, "t3code_home") || strings.Contains(text, "userdata/settings") {
		return true
	}
	home := g.env("T3CODE_HOME")
	if home == "" {
		return false
	}
	home, ok := g.canon(home)
	home = strings.TrimSuffix(g.lower(home), "/")
	return ok && home != "" && strings.Contains(text, home+"/userdata")
}

func (g *guard) mentionsT3Settings(text string) bool {
	text = slashed(text)
	if !g.settings && !g.match(settingsLeafGlobRE, text) {
		return false
	}
	return g.namesT3Data(g.dropT3Worktrees(text))
}

func (g *guard) mentionsT3Folder(text string) bool {
	text = slashed(text)
	if !strings.Contains(text, "t3") {
		return false
	}
	return g.match(t3HomeRE, text) || g.match(t3VarRE, text) || g.textNames(g.fencePaths().t3Dirs, text, false)
}

func (g *guard) mentionsRegistry(text string) bool {
	text = slashed(text)
	if !strings.Contains(text, "sessions") {
		return false
	}
	return g.match(registryHomeRE, text) || g.match(registryVarRE, text) || g.textNames(g.fencePaths().registry, text, true)
}

func (g *guard) mentionsHarnesses(text string) bool {
	text = slashed(text)
	return strings.Contains(text, "harnesses") && g.textNames(g.fencePaths().harnesses, text, true)
}

func (g *guard) standsInHarnesses() bool {
	if !strings.Contains(g.cwd, "harnesses") {
		return false
	}
	here, ok := g.canon(g.cwd)
	return !ok || g.isUnder(g.fencePaths().harnesses, here)
}

func (g *guard) mentionsAgy(text string) bool {
	text = slashed(text)
	if strings.Contains(text, "antigravity-acp/worktrees/") {
		text = g.stripOwnWorktrees(text)
	}
	config := strings.Contains(text, ".gemini/config")
	token := strings.Contains(text, "antigravity-oauth-token")
	if strings.Contains(text, "antigravity-acp/brain/") && !config && !token {
		return false
	}
	if !config && !token && !strings.Contains(text, "providers/antigravity") {
		return false
	}
	return token || g.match(geminiRE, text) || g.match(t3AgyRE, text) || g.textNames(g.fencePaths().agy, text, true)
}

func (g *guard) mentionsFolder(text string) bool {
	if !g.climbs(text) {
		text = strings.ReplaceAll(text, ".claude/worktrees", "CLAUDE_WORKTREES_PATH")
	}
	defer g.plain()()
	return g.match(dotClaudeRE, text)
}

func (g *guard) mentionsLiveRoot(text string) bool {
	r := &g.repo
	text = drop(text, `"'`)
	if !r.isPrimary && r.ownRoot != "" && !g.climbs(text) {
		text = strings.ReplaceAll(text, r.ownRoot+"/", "")
	}
	if r.primaryRoot != "" && strings.Contains(text, r.primaryRoot+"/.claude") {
		return true
	}
	if r.homeRootDir != "" && strings.Contains(text, r.homeRootDir+"/.claude") {
		return true
	}
	return g.matchLine(homeClaudeRE, text) || strings.Contains(text, "../.claude/")
}

func (g *guard) changesFolder(low, norm string) bool {
	return g.matchLine(changeFolderRE, low) || g.matchLine(folderOptionRE, norm)
}

func (g *guard) hasBraceGroup(s string) bool { return g.match(braceGroupRE, s) }

func (g *guard) braceClimbs(w string) bool {
	if !strings.Contains(w, "/") || !g.hasBraceGroup(w) {
		return false
	}
	return strings.Contains(w, "..") || g.match(braceDotRE, w) || strings.Contains(w, ".") && g.match(braceEmptyRE, w)
}
