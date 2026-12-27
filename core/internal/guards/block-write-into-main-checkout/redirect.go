package maincheckout

import (
	"bytes"
	"os"
	"strings"

	"himmel/core/internal/shell"
)

func redirectOp(w string) (rest string, write, ok bool) {
	i := 0
	for i < len(w) && w[i] >= '0' && w[i] <= '9' {
		i++
	}
	if i == 0 && at(w, 0) == '&' && at(w, 1) == '>' {
		i = 1
	}
	if at(w, i) == '>' {
		rest = w[i+1:]
		rest = strings.TrimPrefix(rest, ">")
		return strings.TrimPrefix(rest, "|"), true, true
	}
	if at(w, i) != '<' || at(w, 0) == '&' || strings.Contains(w, "<<") {
		return "", false, false
	}
	if at(w, i+1) == '>' {
		return w[i+2:], true, true
	}
	return w[i+1:], false, true
}

func skipRedirect(i int, rest string) int {
	if rest == "" {
		return i + 2
	}
	return i + 1
}

func optionValue(words []string, i int) int {
	i++
	for i < len(words) {
		rest, _, ok := redirectOp(words[i])
		if !ok {
			break
		}
		i = skipRedirect(i, rest)
	}
	return i
}

func (g *guard) redirectTarget(words []string, i int) (next int, ok bool) {
	rest, write, ok := redirectOp(words[i])
	if !ok {
		return i, false
	}
	if rest == "" {
		i++
		if i < len(words) {
			rest = words[i]
		} else {
			write = false
		}
	}
	if write && !strings.HasPrefix(rest, "&") {
		g.target(rest, follow)
	}
	return i + 1, true
}

func (g *guard) teeWord(words []string) int {
	i := 0
	for i < len(words) {
		w := words[i]
		if g.matches(plainAssignPat, w) {
			i++
			continue
		}
		if !oneOf(w, "sudo", "env", "command", "nohup", "time", "stdbuf") {
			break
		}
		i++
		for i < len(words) && strings.HasPrefix(words[i], "-") {
			if w == "sudo" && oneOf(words[i], "-u", "--user") {
				i++
			}
			i++
		}
	}
	return i
}

func (g *guard) scanRedirects(text string) {
	g.ambiguous(text)
	skel := text
	var bodies []string
	if strings.Contains(text, "$(") || strings.Contains(text, "`") {
		skel, bodies = g.splitSubsts(text)
	}
	for _, clause := range g.splitClauses(skel, true) {
		if g.isColon(clause) || !g.nonblank(clause) {
			continue
		}
		clause, piped := unpipe(clause)
		spaced := g.spaceRedirects(clause)
		start := g.place.folder()
		g.track(spaced, piped)
		words := g.tokenize(spaced)
		tee := g.teeWord(words)
		collect, dashes := false, false
		for i := 0; i < len(words); {
			w := words[i]
			if i == tee && w == "tee" {
				collect = true
				i++
				continue
			}
			if next, ok := g.redirectTarget(words, i); ok {
				i = next
				continue
			}
			if collect {
				switch {
				case dashes:
					g.target(w, follow)
				case w == "--":
					dashes = true
				case !strings.HasPrefix(w, "-"):
					g.target(w, follow)
				}
			}
			i++
		}
		for n := strings.Count(clause, stub); n > 0 && len(bodies) > 0; n-- {
			end := g.place.folder()
			g.place.back(start)
			g.scanRedirects(bodies[0])
			g.place.back(end)
			bodies = bodies[1:]
		}
	}
}

func (g *guard) sameFile(a, b string) bool {
	x, errX := os.ReadFile(g.local(a))
	y, errY := os.ReadFile(g.local(b))
	return errX == nil && errY == nil && bytes.Equal(x, y)
}

func (g *guard) guestExecOnly() bool {
	if g.getenv("HIMMEL_VMSDK") != "" || g.getenv("HIMMEL_GUEST_EXEC_LOG") != "" {
		return false
	}
	m := guestExecPat.Find(shell.Locale{UTF8: g.utf8}, g.cmd)
	if m == nil || !g.matches(guestArgsPat, m[4]) {
		return false
	}
	p := m[1]
	if strings.Contains(p, "..") || strings.Contains(p, "//") || strings.HasPrefix(p, "./") || strings.Contains(p, "/./") {
		return false
	}
	if !strings.HasPrefix(p, "/") {
		p = g.cwd + "/" + p
	}
	if c, ok := g.canon(p, true); !ok || c != p {
		return false
	}
	lib := strings.TrimSuffix(p, "/vm/guest-exec.sh") + "/lib"
	own := g.scripts + "/../lib"
	if g.isLink(lib) || !g.sameFile(p, g.scripts+"/../vm/guest-exec.sh") {
		return false
	}
	for _, f := range []string{"vmsdk.py", "vbox.py"} {
		if g.isLink(lib+"/"+f) || !g.sameFile(lib+"/"+f, own+"/"+f) {
			return false
		}
	}
	if g.exists(lib+"/__pycache__") || g.isLink(lib+"/__pycache__") {
		return false
	}
	entries, _ := os.ReadDir(g.local(lib))
	for _, e := range entries {
		name := e.Name()
		if strings.HasPrefix(name, ".") {
			continue
		}
		if moduleSet.has(name) {
			if g.isLink(lib+"/"+name) || !g.isFile(own+"/"+name) || !g.sameFile(lib+"/"+name, own+"/"+name) {
				return false
			}
		} else if g.isDir(lib+"/"+name) && !g.isDir(own+"/"+name) {
			return false
		}
	}
	return true
}
