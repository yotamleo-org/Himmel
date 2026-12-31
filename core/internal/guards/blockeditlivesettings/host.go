package blockeditlivesettings

import (
	"slices"
	"strings"
)

const (
	kit        = "scripts/handover/chief-kit/"
	inbox      = "scripts/handover/rulings-inbox.sh"
	jira       = "scripts/jira/dist/index.js"
	kitFlags   = " --line --words --title --desc --description --comment "
	jiraFlags  = " --line --words --title --desc --description --why --comment --summary "
	guestExec  = "scripts/vm/guest-exec.sh"
	appendText = kit + "append-results.sh"
)

type hostText struct {
	ok, gh, onlyText bool
	low, vouched     string
}

func isScript(word, path string) bool { return anyStar(word, path, "*/"+path) }

func (g *guard) vouchedFor(p string) bool {
	if strings.HasPrefix(p, "./") && len(p) > 2 && p[2] != '/' {
		p = p[2:]
	}
	if !strings.HasPrefix(p, "/") {
		p = g.cwd + "/" + p
	}
	if strings.Contains(p, "/../") || strings.HasSuffix(p, "/..") {
		return false
	}
	root, _, ok := strings.Cut(p, "/scripts/")
	if !ok || !g.isFile(p) {
		return false
	}
	if real, ok := g.canon(p); !ok || real != p {
		return false
	}
	rel := strings.TrimPrefix(p, root+"/")
	switch {
	case star(kit+"*.sh", rel), rel == inbox:
		if _, ok := g.output("git", "--literal-pathspecs", "-C", root, "ls-files", "--error-unmatch", "--", rel); !ok {
			return false
		}
		if _, ok := g.output("git", "--literal-pathspecs", "-C", root, "diff", "--quiet", "HEAD", "--", rel); !ok {
			return false
		}
	case rel == jira:
	default:
		return false
	}
	if top, _ := g.output("git", "-C", root, "rev-parse", "--show-toplevel"); top != root {
		return false
	}
	a, ok := g.commonDir(root)
	if !ok {
		return false
	}
	b, ok := g.commonDir(g.cwd)
	return ok && a != "" && a == b
}

func (g *guard) readHostText() (h hostText) {
	if !g.tok || g.substitutes() || len(g.seps) != 1 || g.seps[0] != "" {
		return
	}
	var words []int
	assigned, key := false, false
	for k, w := range g.w {
		if w.Expands {
			return
		}
		if w.Redirect != "" {
			continue
		}
		if w.Assignment {
			if len(words) == 0 && g.match(projectKeyRE, w.Text) {
				key = true
				continue
			}
			if len(words) == 0 {
				return
			}
			assigned = true
		}
		words = append(words, k)
	}
	n := len(words)
	if n == 0 {
		return
	}
	low := func(j int) string { return g.w[words[j]].low }
	text := func(j int) string { return g.w[words[j]].Text }
	mask, sure := map[int]bool{}, map[int]bool{}
	hide := func(j int) { mask[words[j]] = true }

	script, first := low(0), 1
	if oneOf(script, "bash", "sh", "node") && n > 1 {
		if strings.HasPrefix(low(1), "-") {
			script = ""
		} else {
			script, first = low(1), 2
		}
	}
	if key && !isScript(script, jira) {
		return
	}
	var known *bool
	flags := func(list string) {
		mark := func(j int) {
			if known == nil {
				v := g.vouchedFor(text(first - 1))
				known = &v
			}
			if *known {
				hide(j)
				sure[words[j]] = true
			}
		}
		for j := first; j < n; j++ {
			cur, prev, earlier := text(j), text(j-1), ""
			if j > 1 {
				earlier = text(j - 2)
			}
			switch {
			case cur == "--":
				return
			case star("--*=*", cur):
				if !star("--*=*", prev) && strings.HasPrefix(prev, "-") {
					continue
				}
				if strings.Contains(list, " "+before(cur, "=")+" ") {
					mark(j)
				}
			case strings.HasPrefix(cur, "-"):
			default:
				if !star("--*=*", earlier) && strings.HasPrefix(earlier, "-") {
					continue
				}
				if cur != "" && strings.Contains(list, " "+prev+" ") {
					mark(j)
				}
			}
		}
	}
	switch {
	case isScript(script, guestExec):
		for j := first; j < n; j++ {
			if low(j) == "--" {
				for j++; j < n; j++ {
					hide(j)
				}
			}
		}
	case isScript(script, appendText):
		if n > first+1 {
			hide(first + 1)
		}
	case isScript(script, jira):
		if n > first+2 && low(first) == "comment" {
			j := first + 2
			if low(j) == "--edit" {
				j += 2
			}
			if j < n && !strings.HasPrefix(low(j), "-") {
				hide(j)
			}
		}
		for j := first; j < n && text(j) != "--"; j++ {
			if oneOf(low(j-1), "--comment", "--desc", "--description", "--summary", "--title") {
				hide(j)
			}
		}
		flags(jiraFlags)
	case isScript(script, kit+"*.sh"), isScript(script, inbox):
		flags(kitFlags)
	case script == "gh":
		if first != 1 || text(0) != "gh" || n <= 2 {
			return
		}
		what := low(1) + " " + low(2)
		if !strings.HasPrefix(what, "api ") && !oneOf(what, "pr comment", "pr review", "pr create", "pr edit", "issue comment") {
			return
		}
		if slices.ContainsFunc(words, func(k int) bool { return g.w[k].Globs }) {
			return
		}
		api := low(1) == "api"
		for j := 2; j < n; j++ {
			cur, prev, earlier := text(j), text(j-1), text(j-2)
			if cur == "--" {
				break
			}
			if !strings.HasPrefix(prev, "-") && (anyStar(cur, "--body=*", "--title=*", "--message=*") || api && strings.HasPrefix(cur, "--raw-field=")) {
				hide(j)
			}
			if !strings.HasPrefix(cur, "-") && !strings.HasPrefix(earlier, "-") &&
				(oneOf(prev, "-b", "--body", "-t", "--title", "--message") || api && oneOf(prev, "-f", "--raw-field")) {
				hide(j)
			}
		}
		h.gh = len(mask) > 0
	}
	if len(mask) == 0 || assigned && !h.gh {
		return
	}
	h.onlyText = len(sure) > 0
	var all, some strings.Builder
	for k, w := range g.w {
		if w.Globs {
			h.onlyText = false
		}
		piece := w.low + " "
		if w.Redirect != "" {
			piece = w.Redirect + " " + piece
		}
		if !mask[k] {
			all.WriteString(piece)
		} else if w.Globs {
			return
		}
		if !sure[k] {
			some.WriteString(piece)
		}
	}
	h.ok, h.low, h.vouched = true, all.String(), some.String()
	return
}
