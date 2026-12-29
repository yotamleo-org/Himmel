package maincheckout

import (
	"os"
	"strings"
)

type place struct {
	cwd        string
	unresolved bool
	pushed     int
	pure       bool
	first      bool
	sure       bool
	safe       string
	kept       bool
	changed    []string
}

type folder struct {
	cwd        string
	unresolved bool
	pushed     int
}

func (p *place) folder() folder { return folder{p.cwd, p.unresolved, p.pushed} }

func (p *place) back(f folder) { p.cwd, p.unresolved, p.pushed = f.cwd, f.unresolved, f.pushed }

func isTemp(lower string) bool { return tempSet.has(lower) }

func (g *guard) inLuna(p string) bool {
	if g.luna == nil {
		root, inherited := g.lookupEnv("_bwimc_luna_root")
		if !inherited && g.home != "" {
			dir := strings.TrimSuffix(g.home, "/") + "/Documents/luna"
			if g.isDir(dir) && !g.isLink(dir) {
				if c, ok := g.canon(dir, true); ok && c == dir {
					root = c
				}
			}
		}
		g.luna = &root
	}
	return *g.luna != "" && (p == *g.luna || strings.HasPrefix(p, *g.luna+"/"))
}

func (g *guard) checkCanon(canon, raw, abs string) {
	if canon == "" {
		g.deny("cannot-canonicalise", raw, abs, "")
	}
	if g.inLuna(canon) {
		return
	}
	v := g.verdictOf(canon)
	switch v.code {
	case 0:
	case 1, 2:
		if v.root != "" && canon == v.root+"/.single-writer" {
			if !g.workerSession() {
				return
			}
			g.deny("worker-marker", raw, canon, v.root)
		}
		if v.code == 1 {
			g.deny("main", raw, canon, v.root)
		}
		g.deny("primary-feature", raw, canon, v.root)
	default:
		g.deny("unreadable", raw, canon, v.root)
	}
}

func (g *guard) checkAbs(abs, raw, mode string) {
	if root := g.chroot; root != "" {
		if root == "$" {
			g.deny("unresolved-chroot", raw, abs, "")
		}
		if strings.HasPrefix(abs, "/") {
			g.chroot = ""
			bare := strings.TrimSuffix(root, "/")
			g.checkAbs(root, raw, follow)
			g.checkAbs(bare+abs, raw, mode)
			inside, ok := g.canonInside(bare, abs)
			if !ok {
				g.deny("unresolved-chroot", raw, abs, "")
			}
			g.checkAbs(bare+inside, raw, mode)
			g.chroot = root
		}
	}
	if isTemp(lowerASCII(abs)) {
		if nullSet.has(abs) {
			return
		}
		canon, ok := g.canon(abs, mode != entry)
		if !ok || isTemp(lowerASCII(canon)) {
			return
		}
	}
	if mode == entry || mode == both {
		canon, _ := g.canon(abs, false)
		g.checkCanon(canon, raw, abs)
	}
	if mode == follow || mode == both {
		canon, _ := g.canon(abs, true)
		g.checkCanon(canon, raw, abs)
	}
}

func (g *guard) onto(cwd, p string) string {
	if g.absolute(p) {
		return p
	}
	return strings.TrimSuffix(cwd, "/") + "/" + p
}

func (g *guard) checkGlob(raw, cwd string) {
	if anyOf(raw, pwdStub+stub) {
		g.checkTarget(raw, cwd, follow)
		return
	}
	if prefix, ok := g.globPrefix(raw); ok {
		g.checkAbs(g.onto(cwd, prefix), raw, follow)
	}
}

func cutAny(s string, prefixes ...string) (string, bool) {
	for _, p := range prefixes {
		if rest, ok := strings.CutPrefix(s, p); ok {
			return rest, true
		}
	}
	return s, false
}

func (g *guard) checkTarget(raw, cwd, mode string) {
	if anyOf(raw, pwdStub+stub) {
		rest, isQuoted := strings.CutPrefix(raw, `"`)
		rest, ok := cutAny(rest, "$("+pwdStub+")", "`"+pwdStub+"`")
		if ok && (rest == "" || rest == `"` || strings.HasPrefix(rest, "/") || strings.HasPrefix(rest, `"/`)) {
			raw = "." + rest
			if isQuoted {
				raw = `"` + raw
			}
		}
		if anyOf(raw, pwdStub+stub) {
			g.checkStubbed(raw, cwd)
			return
		}
		g.guardCd(raw, mode)
	}
	abs, ok := g.resolve(raw, cwd)
	if !ok {
		g.checkGlob(raw, cwd)
		return
	}
	g.checkAbs(abs, raw, operandMode(raw, mode))
}

func (g *guard) checkStubbed(raw, cwd string) {
	head := raw
	for _, open := range []string{"$(", "`"} {
		for _, mark := range []string{stub, pwdStub} {
			head = before(head, open+mark)
		}
	}
	prefix, ok := g.expandRaw(head)
	prefix = chomp(prefix)
	if !ok || dynamic(prefix) {
		return
	}
	prefix = chomp(g.unmark(dirPrefix(prefix)))
	g.guardCd(prefix, follow)
	g.checkAbs(g.onto(cwd, prefix), raw, follow)
}

func (g *guard) target(raw, mode string) {
	g.guardCd(raw, mode)
	g.checkTarget(raw, g.place.cwd, mode)
}

func (g *guard) chdirModel(raw string) {
	p := &g.place
	p.sure = false
	if raw == "" || dynamic(raw) || anyOf(raw, `*[?\`) || strings.Count(raw, `"`)%2 == 1 || strings.Count(raw, "'")%2 == 1 {
		p.unresolved = true
		return
	}
	arg := g.unquote(raw)
	if !g.absolute(arg) && (p.unresolved || p.cwd != g.cwd) {
		p.unresolved = true
		return
	}
	r, ok := g.resolved(arg, p.cwd)
	if ok {
		p.cwd = r
	}
	p.unresolved = !ok
}

func (g *guard) rootModel(raw, dir string) {
	g.chroot = "$"
	if dynamic(raw) || anyOf(raw, `*[?\`) {
		return
	}
	if !strings.HasPrefix(raw, "/") && (g.place.unresolved || dir != "" && dir != "/") {
		return
	}
	r, ok := g.resolved(raw, g.place.cwd)
	if !ok {
		return
	}
	if r, ok = g.canon(r, true); !ok {
		return
	}
	switch {
	case r == "/":
		g.chroot = ""
	case strings.HasPrefix(r, "/"):
		g.chroot = r
	}
}

func (g *guard) canonInside(root, rest string) (string, bool) {
	cur := ""
	hops := 0
	for rest != "" {
		var part string
		part, rest, _ = strings.Cut(rest, "/")
		switch part {
		case "", ".":
			continue
		case "..":
			cur = shortDir(cur)
			continue
		}
		p := root + cur + "/" + part
		if !g.isLink(p) {
			cur += "/" + part
			continue
		}
		if hops++; hops > 40 {
			return "", false
		}
		link, err := os.Readlink(g.local(p))
		if err != nil {
			return "", false
		}
		if link = chomp(link); strings.HasPrefix(link, "/") {
			cur = ""
		}
		rest = link + "/" + rest
	}
	if cur == "" {
		cur = "/"
	}
	return chomp(cur), true
}

func silencing(word string) bool {
	w, ok := strings.CutSuffix(word, "/dev/null")
	if !ok {
		return false
	}
	if len(w) > 1 && w[0] >= '0' && w[0] <= '2' {
		return oneOf(w[1:], "<", ">", ">>")
	}
	return oneOf(w, ">", ">>", "&>", "<")
}

func dotted(arg string) bool {
	return arg == "." || arg == ".." || strings.HasPrefix(arg, "./") || strings.HasPrefix(arg, "../")
}

func (g *guard) cdFails(isAbs bool, arg, from string, rest []string) (fails, missing bool) {
	for _, w := range rest {
		if !silencing(w) {
			return true, false
		}
	}
	if !isAbs && g.cdpathTaint && !dotted(arg) {
		return true, false
	}
	r, ok := g.resolved(arg, from)
	if !ok || g.searchable(r) {
		return false, false
	}
	if p := "/" + arg + "/"; strings.Contains(p, "/../") || strings.Contains(p, "/./") {
		return true, false
	}
	a := r
	for a != "" && !g.exists(a) && !g.isLink(a) {
		if !strings.Contains(a, "/") {
			return true, false
		}
		a = shortDir(a)
	}
	parent := a
	if parent == "" {
		parent = "/"
	}
	return true, a != r && g.isDir(parent)
}

func (g *guard) noteChanges(words []string) {
	p := &g.place
	verb, find, dashes := false, false, false
	for _, t := range words {
		u := g.unquote(t)
		if verb {
			if !dashes && u == "--" {
				dashes = true
				continue
			}
			if u == "" || strings.HasPrefix(u, "-") && !dashes {
				continue
			}
			if dynamic(t) || anyOf(t, `*[?\`) || p.unresolved && !strings.HasPrefix(u, "/") {
				p.changed = []string{"*"}
				continue
			}
			r, ok := g.resolved(u, p.cwd)
			if !ok {
				p.changed = []string{"*"}
				continue
			}
			c, ok := g.canon(r, true)
			if !ok {
				c = r
			}
			p.changed = append(p.changed, strings.TrimSuffix(r, "/"), strings.TrimSuffix(c, "/"))
			continue
		}
		b := base(u)
		switch {
		case mutVerbSet.has(b):
			verb = true
		case b == "xargs":
			p.changed = []string{"*"}
		case b == "find":
			find = true
		case mutFindSet.has(b):
			if find {
				p.changed = []string{"*"}
			}
		case g.firstWord(u) != u && g.matches(mutWordPat, u):
			p.changed = []string{"*"}
		}
	}
}

func (g *guard) maybeChanged(path string) bool {
	if len(g.place.changed) == 0 {
		return false
	}
	c, ok := g.canon(path, true)
	if !ok {
		c = path
	}
	for _, list := range g.place.changed {
		for _, t := range strings.Split(list, "\n") {
			if t == "" {
				continue
			}
			if t == "*" || strings.HasPrefix(path+"/", t+"/") || strings.HasPrefix(c+"/", t+"/") {
				return true
			}
		}
	}
	return false
}

func (g *guard) track(clause string, piped bool) {
	p := &g.place
	first := p.first
	p.first = false
	words := g.tokenize(clause)
	n := len(words)
	lead := 0
	for lead < n && leadSet.has(g.unquote(words[lead])) {
		lead++
	}
	if lead == n {
		return
	}
	verb := g.unquote(words[lead])
	if p.kept {
		j := lead
		for j < n && g.matches(assignWordPat, words[j]) {
			j++
		}
		if j < n && !strings.Contains(" "+keptCwdWords+" ", " "+words[j]+" ") {
			p.unresolved = true
		}
	}
	if !oneOf(verb, "echo", "printf", "cat", "tee", "touch", "sed", "grep") {
		p.sure = false
	}
	keep := false
	switch verb {
	case "cd", "pushd":
		keep = g.trackCd(verb, words, lead, first, piped)
	case "popd":
		p.unresolved = true
	}
	if verb != "mkdir" {
		p.pure = false
	}
	g.noteChanges(words)
	if piped && !keep && oneOf(verb, "cd", "pushd", "popd") {
		p.unresolved = true
	}
	for j, w := range words {
		if j != lead && oneOf(g.unquote(w), "cd", "pushd", "popd") {
			p.unresolved = true
		}
	}
}

func (g *guard) trackCd(verb string, words []string, lead int, first, piped bool) (keep bool) {
	p := &g.place
	i, n := lead+1, len(words)
	physical := false
options:
	for i < n {
		switch g.unquote(words[i]) {
		case "-P":
			physical = true
		case "-L", "-e", "-@":
		case "--":
			i++
			break options
		default:
			break options
		}
		i++
	}
	if i >= n {
		switch {
		case verb == "cd" && g.home != "" && !g.homeTaint:
			p.cwd, p.unresolved = g.home, false
		case verb == "cd" || p.pushed >= 1:
			p.unresolved = true
		}
		return false
	}
	raw := words[i]
	push := func() {
		if verb == "pushd" {
			p.pushed++
		}
	}
	if g.unquote(raw) == "-" {
		p.unresolved = true
		return false
	}
	if strings.Contains(raw, "`") || strings.Contains(raw, "$(") {
		push()
		p.unresolved = true
		return false
	}
	if (raw[0] == '+' || raw[0] == '-') && digit(g.ch(raw, 1)) {
		p.unresolved = true
		return false
	}
	arg := g.unquote(raw)
	isAbs := g.absolute(arg)
	push()
	if !isAbs && p.unresolved {
		return false
	}
	fails, missing := g.cdFails(isAbs, arg, p.cwd, words[i+1:])
	if fails {
		r, ok := g.resolved(arg, p.cwd)
		if missing && p.pure && !p.unresolved && p.cwd == g.cwd && ok && !g.maybeChanged(r) {
			p.cwd = r
		} else {
			p.unresolved = true
		}
		return false
	}
	r, ok := g.resolved(arg, p.cwd)
	if physical && strings.Contains("/"+arg+"/", "/../") || !ok || g.maybeChanged(r) {
		p.unresolved = true
		return false
	}
	p.cwd, p.unresolved = r, false
	if !first || lead != 0 || i != 1 || !strings.HasPrefix(arg, "/") || !g.plainWord(raw) {
		return false
	}
	outside := func(c string) bool {
		v := g.verdictOf(c)
		return v.code == 0 && v.root == ""
	}
	if !piped && !g.origDynamic {
		if c, ok := g.canon(r, true); ok && c != "" && (g.inLuna(c) || outside(c)) {
			p.sure, p.safe = true, c
		}
	}
	if piped && g.origOneCd {
		if c, ok := g.canon(r, true); ok && c != "" && outside(c) {
			p.kept = true
			return true
		}
	}
	return false
}

func (g *guard) guardCd(raw, mode string) {
	p := &g.place
	if g.homeTaint {
		w := raw
		if at(w, 0) == '"' || at(w, 0) == '\'' {
			w = w[1:]
		}
		rest, named := strings.CutPrefix(w, "$HOME")
		if w == "~" || strings.HasPrefix(w, "~/") || strings.HasPrefix(w, "${HOME}") ||
			named && !g.nameChar(g.ch(rest, 0)) {
			g.deny("home-reassigned", raw, "", "")
		}
	}
	if g.absolute(raw) || dynamic(raw) {
		return
	}
	if (raw == "~" || strings.HasPrefix(raw, "~/")) && g.absolute(g.home) {
		return
	}
	if p.unresolved {
		g.deny("unresolved-cd", raw, "", "")
	}
	switch {
	case p.sure:
		if !g.plainWord(raw) && p.cwd != g.cwd {
			g.checkTarget(raw, g.cwd, mode)
		}
		if p.safe != p.cwd {
			from := p.safe
			if from == "" {
				from = g.cwd
			}
			g.checkTarget(raw, from, mode)
		}
	case p.cwd != g.cwd:
		g.checkTarget(raw, g.cwd, mode)
	}
}

func asciiOnly(s, extra string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte(extra, c) >= 0) {
			return false
		}
	}
	return true
}

func (g *guard) plainWord(w string) bool {
	if len(w) >= 3 && (w[0] == '"' || w[0] == '\'') && w[len(w)-1] == w[0] {
		w = w[1 : len(w)-1]
		if w[0] == ' ' || w[len(w)-1] == ' ' || strings.Contains(w, " /") || strings.Contains(w, "/ ") || !asciiOnly(w, "._/+,@: -") {
			return false
		}
	} else if w == "" || !asciiOnly(w, "._/+,@:-") {
		return false
	}
	return w != ".." && !strings.HasPrefix(w, "../") && !strings.Contains(w, "/../") && !strings.HasSuffix(w, "/..")
}

func (g *guard) commitTarget(clause, cwd string) (dir string, ok bool) {
	words := g.tokenize(clause)
	n := len(words)
	word := func(i int) string {
		if i < n {
			return words[i]
		}
		return ""
	}
	dir, ok = cwd, true
	for i := 1; i < n && lowerASCII(words[i]) != "commit"; i++ {
		switch words[i] {
		case "-C":
			i++
			if r, found := g.resolved(word(i), dir); found {
				dir = r
			} else {
				ok = false
			}
		case "--work-tree":
			i++
		}
	}
	gitDir := ""
	for i := 1; i < n && lowerASCII(words[i]) != "commit"; i++ {
		switch t := words[i]; {
		case t == "-C" || t == "--work-tree":
			i++
		case strings.HasPrefix(t, "--git-dir="):
			gitDir = t[len("--git-dir="):]
		case t == "--git-dir":
			i++
			gitDir = word(i)
		}
	}
	if gitDir != "" {
		if r, found := g.resolved(gitDir, dir); found {
			dir = strings.TrimSuffix(r, "/.git")
		} else {
			ok = false
		}
	}
	if !ok {
		dir = cwd
	}
	return dir, ok
}

func (g *guard) checkCommit(clause, label string) {
	dir, ok := g.commitTarget(clause, g.place.cwd)
	if !ok {
		g.deny("unresolved-git-target", label, dir, "")
	}
	if g.sourced {
		g.checkFolder(dir)
	} else {
		g.checkCommitFolder(dir)
	}
}

func (g *guard) checkCommitFolder(dir string) { g.checkAbs(dir, "cwd:"+dir+" (git commit)", follow) }

func (g *guard) checkFolder(cwd string) {
	if g.lookPath("git") == "" || g.onMain(cwd) != 0 {
		return
	}
	root, _ := g.git(cwd, "rev-parse", "--show-toplevel")
	if root != "" && g.isFile(root+"/.single-writer") {
		return
	}
	g.refuse("⛔ block-terminal-write-fence: refusing a write-shaped terminal command —\n" +
		"    the effective repo is checked out on its default branch (main/master).\n" +
		"    (command: " + g.cmd + ")\n" +
		"    (cwd: " + cwd + ")\n" +
		"\n" +
		"    Feature work belongs in a worktree per CLAUDE.md, not on the primary\n" +
		"    main checkout (write-on-main class). To proceed:\n" +
		"      - run the command from a type/slug worktree, or\n" +
		"      - touch \"" + root + "/.single-writer\" if this repo commits to main by design.\n")
}
