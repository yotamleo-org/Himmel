package maincheckout

import "strings"

type gitCall struct {
	clause            string
	dir, gitDir, tree string
	sub               string
	args              []string
	unresolved, runs  bool
	config            bool
	env               gitEnv
}

func (g *guard) refuseGit(kind, target, dir string) { g.deny(kind, target, dir, "") }

func (g *guard) onlyRoot(root string) bool {
	s := g.gitRun
	if dynamic(root) || anyOf(root, `*[?\`) || !strings.HasPrefix(root, "/") && s.unresolved {
		return false
	}
	r, ok := g.resolved(root, s.cwd)
	if !ok {
		return false
	}
	r, ok = g.canon(r, true)
	return ok && r == "/"
}

func (g *guard) assign(e *gitEnv, t string) bool {
	if !g.assignment(t) {
		return false
	}
	name, v, _ := strings.Cut(t, "=")
	switch {
	case name == "GIT_DIR":
		e.dir = v
	case name == "GIT_WORK_TREE":
		e.tree = v
	case name == "GIT_INDEX_FILE":
		e.index = v
	case name == "GIT_CONFIG_GLOBAL":
		e.configGlobal = v
		e.config = true
	case name == "GIT_CONFIG_SYSTEM":
		e.system = v
		e.config = true
	case name == "GIT_CONFIG_COUNT", name == "GIT_CONFIG_PARAMETERS", strings.HasPrefix(name, "GIT_CONFIG_KEY_"):
		e.config = true
		g.gitRun.repoint = true
	case strings.HasPrefix(name, "GIT_CONFIG"):
		e.config = true
	case strings.HasPrefix(name, "GIT_"):
		e.other = true
	}
	return true
}

func (e *gitEnv) unset(name string) {
	switch name {
	case "GIT_DIR":
		e.dir = ""
	case "GIT_WORK_TREE":
		e.tree = ""
	case "GIT_INDEX_FILE":
		e.index = ""
	case "GIT_CONFIG_GLOBAL":
		e.configGlobal = ""
	case "GIT_CONFIG_SYSTEM":
		e.system = ""
	}
}

func (g *guard) gitExport(verb string, words []string) {
	e := &g.gitRun.env
	for _, w := range words {
		if verb == "unset" {
			e.unset(g.unquote(w))
			continue
		}
		if g.assignment(w) {
			if g.envRuns(w) {
				e.runs = true
			}
			g.assign(e, w)
		}
		switch {
		case strings.HasPrefix(w, "GIT_CONFIG_COUNT"), strings.HasPrefix(w, "GIT_CONFIG_PARAMETERS"), strings.HasPrefix(w, "GIT_CONFIG_KEY_"):
			e.config = true
			g.gitRun.repoint = true
		case strings.HasPrefix(w, "GIT_CONFIG"):
			e.config = true
		}
	}
}

func (g *guard) gitCd(words []string, cwd string) {
	s := g.gitRun
	i := 0
options:
	for i < len(words) {
		switch g.unquote(words[i]) {
		case "-L", "-P", "-e", "-@":
		case "--":
			i++
			break options
		default:
			break options
		}
		i++
	}
	if i == len(words) {
		if g.home != "" && !g.homeTaint {
			s.cwd, s.unresolved = g.home, false
		} else {
			s.unresolved = true
		}
		return
	}
	if g.unquote(words[i]) == "-" {
		s.unresolved = true
		return
	}
	r, ok := g.resolved(words[i], cwd)
	if ok {
		s.cwd = r
	}
	s.unresolved = !ok
}

func (g *guard) envWords(c *gitCall, words []string, i int, cwd *string) int {
	for ; i < len(words); i++ {
		t := g.unquote(words[i])
		if g.assignment(t) && g.envRuns(t) {
			c.runs = true
		}
		option, v := "", ""
		name, val, _ := strings.Cut(t, "=")
		switch {
		case oneOf(t, "-", "-i", "--ignore-environment"):
			c.env.clear()
			c.env.config = false
			c.runs = false
		case strings.HasPrefix(t, "--"):
			switch {
			case name == "--unset":
				option = "u"
			case name == "--chdir":
				option = "C"
			case name == "--split-string":
				option = "S"
			case t == "--argv0":
				i++
			}
			if option != "" {
				v = val
			}
		case strings.HasPrefix(t, "-"):
			for k := 1; k < len(t) && option == ""; k++ {
				switch t[k] {
				case 'i':
					c.env.clear()
					c.runs = false
				case 'u', 'C', 'a', 'S':
					option, v = t[k:k+1], t[k+1:]
				}
			}
		case !g.assign(&c.env, t):
			return i
		}
		if option != "" && v == "" {
			i++
			if i < len(words) {
				v = g.unquote(words[i])
			}
		}
		switch option {
		case "u":
			c.env.unset(v)
		case "C":
			if r, ok := g.resolved(v, *cwd); ok {
				*cwd = r
			} else {
				c.unresolved = true
			}
		case "S":
			if strings.Contains(v, "git") {
				g.refuseGit("unresolved-git-target", c.clause, *cwd)
			}
		}
	}
	return i
}

func (g *guard) gitClause(clause string) {
	s := g.gitRun
	if !s.jailed {
		if p := g.stripPrefix(clause); p.root != "" && !g.onlyRoot(p.root) {
			s.jailed = true
			g.gitClause(p.rest)
			s.jailed = false
			return
		}
	}
	c := &gitCall{clause: clause, env: s.env, config: s.env.config, runs: s.env.runs}
	cwd := s.cwd
	words := g.tokenize(clause)
	i := 0
	for i < len(words) && leadSet.has(g.unquote(words[i])) {
		i++
	}
	if n := len(words); n > 0 {
		switch last := words[n-1]; {
		case last == "}" || last == ")":
			words = words[:n-1]
		case strings.HasSuffix(last, ")"):
			words[n-1] = strings.TrimSuffix(last, ")")
		}
	}
	if i >= len(words) {
		return
	}
	verb := g.unquote(words[i])
	switch verb {
	case "cd", "pushd", "popd":
		if !s.unresolved {
			s.others = append(s.others, s.cwd)
		}
		if verb == "popd" {
			s.unresolved = true
		} else {
			g.gitCd(words[i+1:], cwd)
		}
		return
	case "export", "unset", "declare", "typeset", "readonly":
		g.gitExport(verb, words[i+1:])
		return
	}
	if s.wrapRuns {
		c.runs = true
	}
	onlyAssigns := true
leading:
	for i < len(words) {
		t := words[i]
		if g.assignment(t) {
			if g.envRuns(t) {
				c.runs = true
			}
			g.assign(&c.env, t)
			i++
			continue
		}
		onlyAssigns = false
		switch g.unquote(t) {
		case "env":
			i = g.envWords(c, words, i+1, &cwd)
			continue
		case "command", "exec", "nohup", "time":
		case "setsid":
			for i+1 < len(words) && strings.HasPrefix(g.unquote(words[i+1]), "-") {
				i++
			}
		default:
			break leading
		}
		i++
	}
	if i >= len(words) {
		if onlyAssigns {
			runs := c.runs || s.env.runs
			config := c.env.config || s.env.config
			s.env = c.env
			s.env.runs, s.env.config = runs, config
		}
		return
	}
	if !oneOf(base(g.unquote(words[i])), "git", "git.exe", "GIT", "GIT.EXE", "Git.exe") {
		g.gitWrapped(clause, s.cwd, s.unresolved, c.env.dir+c.env.tree+c.env.index, c.runs)
		return
	}
	c.config = c.env.config
	g.gitWords(c, words[i+1:], cwd)
	g.gitJudge(c)
}

func (g *guard) gitWords(c *gitCall, words []string, cwd string) {
	word := func(i int) string {
		if i < len(words) {
			return words[i]
		}
		return ""
	}
	c.dir = cwd
	if g.gitRun.unresolved {
		c.unresolved = true
	}
	setting := func(entry string, unknown bool) {
		c.config = true
		g.configKey(entry)
		if !configSafe(entry, unknown) {
			c.runs = true
		}
	}
options:
	for i := 0; i < len(words); i++ {
		t := g.unquote(words[i])
		switch {
		case t == "-C":
			i++
			if r, ok := g.resolved(word(i), c.dir); ok {
				c.dir = r
			} else {
				c.unresolved = true
			}
		case t == "-c" || t == "--config-env":
			i++
			setting(g.unquote(word(i)), t != "-c")
		case strings.HasPrefix(t, "--config-env="):
			setting(t[len("--config-env="):], true)
		case strings.HasPrefix(t, "-c"):
			setting(t[2:], false)
		case strings.HasPrefix(t, "--exec-path="):
			c.runs = true
		case oneOf(t, "--git-dir", "--work-tree", "--namespace", "--super-prefix"):
			i++
		case !strings.HasPrefix(t, "-"):
			break options
		}
	}
	i := 0
subcommand:
	for ; i < len(words); i++ {
		t := g.unquote(words[i])
		switch {
		case oneOf(t, "-C", "-c", "--namespace", "--config-env", "--super-prefix"):
			i++
		case strings.HasPrefix(t, "--git-dir="):
			c.gitDir = after(words[i], "=")
		case t == "--git-dir":
			i++
			c.gitDir = word(i)
		case strings.HasPrefix(t, "--work-tree="):
			c.tree = after(words[i], "=")
		case t == "--work-tree":
			i++
			c.tree = word(i)
		case !strings.HasPrefix(t, "-"):
			c.sub = t
			break subcommand
		}
	}
	for i++; i < len(words); i++ {
		if rest, _, ok := redirectOp(words[i]); ok {
			if rest == "" {
				i++
			}
			continue
		}
		c.args = append(c.args, g.unquoted(words[i]))
	}
}

func firstPlain(args []string) string {
	for _, a := range args {
		if !strings.HasPrefix(a, "-") {
			return a
		}
	}
	return ""
}

func (g *guard) gitJudge(c *gitCall) {
	s := g.gitRun
	switch c.sub {
	case "remote":
		if oneOf(firstPlain(c.args), "add", "set-url") {
			s.repoint = true
		} else {
			s.network = true
		}
	case "push", "fetch", "pull", "ls-remote":
		s.network = true
	}
	if s.repoint && s.network {
		g.gitSub = c.sub
		g.refuseGit("repointed-remote", c.clause, c.dir)
	}
	if c.sub == "push" {
		g.refuseJailed(c)
		g.gitSub = "push"
		if len(c.args) > 0 {
			g.gitPush(c.clause, c.dir, c.unresolved || s.unresolved, c.args)
		}
		g.gitSub = ""
		g.gitAlternatives(c.clause)
		return
	}
	if s.xargs && c.sub == "" {
		g.gitSub = "(xargs stdin)"
		g.refuseGit("unresolved-git-target", c.clause, c.dir)
	}
	if s.injected && !xargsSafeSet.has(c.sub) {
		g.gitSub = c.sub + " (xargs args)"
		g.refuseGit("unresolved-git-target", c.clause, c.dir)
	}
	g.gitOutputs(c)
	if c.sub == "worktree" {
		g.gitWorktree(c)
	}
	if !c.runs && g.argsRun(c.sub, c.args) {
		c.runs = true
	}
	if !(c.config && oneOf(c.sub, "pull", "fetch", "archive")) && !c.runs && g.gitReads(c.sub, c.args) {
		return
	}
	g.refuseJailed(c)
	g.gitSub = c.sub
	if c.runs {
		g.gitSub += programText
	}
	g.gitWrites(c)
	g.gitSub = ""
	g.gitAlternatives(c.clause)
}

func (g *guard) refuseJailed(c *gitCall) {
	if g.gitRun.jailed {
		g.refuseGit("chroot-git", c.clause, c.dir)
	}
}

func anchored(p string) bool { return p != "" && strings.IndexByte("/~$", p[0]) >= 0 }

func (g *guard) resolveGit(raw, dir string) string {
	r, ok := g.resolved(raw, dir)
	if !ok {
		g.refuseGit("unresolved-git-target", raw, dir)
	}
	return r
}

func (g *guard) gitOutputs(c *gitCall) {
	tree := c.tree
	if tree == "" {
		tree = c.env.tree
	}
	check := func(file string) {
		g.gitSub = c.sub + " --output"
		g.refuseJailed(c)
		if !anchored(file) {
			if c.unresolved {
				g.refuseGit("unresolved-git-target", c.clause, c.dir)
			}
			if tree != "" {
				g.checkTarget(file, g.resolveGit(tree, c.dir), follow)
			}
		}
		g.checkTarget(file, c.dir, follow)
		g.gitSub = ""
	}
	writer := c.sub == "archive" || c.sub == "format-patch"
	want := false
	bundle := 0
	for _, a := range c.args {
		if want {
			want = false
			check(a)
			continue
		}
		if c.sub == "archive" && g.longIs(a, "output", 1) {
			if v, ok := optValue(a); ok {
				a = "--output=" + v
			} else {
				a = "--output"
			}
		}
		file, ok := "", false
		switch {
		case a == "--":
			if c.sub != "bundle" || bundle != 1 {
				return
			}
			want = true
		case a == "--output":
			want = true
		case strings.HasPrefix(a, "--output="):
			file, ok = a[len("--output="):], true
		case c.sub == "format-patch" && a == "--output-directory", writer && a == "-o":
			want = true
		case c.sub == "format-patch" && strings.HasPrefix(a, "--output-directory="):
			file, ok = after(a, "="), true
		case writer && len(a) > 1 && a[0] == '-' && a[1] != '-' && strings.Contains(a[1:], "o"):
			file = after(a, "o")
			ok = file != ""
			want = !ok
		case c.sub == "bundle" && a == "create":
			if bundle == 0 {
				bundle = 1
			}
		case c.sub == "bundle" && !strings.HasPrefix(a, "-") && bundle == 1:
			file, ok = a, true
			bundle = 2
		}
		if ok {
			check(file)
		}
	}
}

func (g *guard) gitWorktree(c *gitCall) {
	s := g.gitRun
	verb, dst, name := "", "", ""
	count := 0
	plain := true
	skip, skipName, dashes := false, false, false
	for _, a := range c.args {
		if skip {
			if skipName {
				name = a
			}
			skip, skipName = false, false
			continue
		}
		if !dashes {
			switch {
			case a == "--":
				plain = false
				dashes = verb != ""
				continue
			case a == "--reason":
				plain = false
				skip = true
				continue
			case a == "-q" || a == "--quiet":
				continue
			case a == "-b":
				if name != "" {
					plain = false
				}
				skip, skipName = true, true
				continue
			case strings.HasPrefix(a, "--"):
				plain = false
				continue
			case strings.HasPrefix(a, "-"):
				plain = false
				last := at(a, len(a)-1)
				skip = !g.matches(newBranchPat, a) && (last == 'b' || last == 'B')
				continue
			}
		}
		if verb == "" {
			verb = a
			continue
		}
		count++
		if verb == "add" && count == 1 || verb == "move" && count == 2 {
			dst = a
		}
		if verb == "add" && count == 1 && name == "" {
			plain = false
		}
	}
	if dst == "" {
		return
	}
	g.gitSub = "worktree " + verb
	g.refuseJailed(c)
	if !anchored(dst) && c.unresolved {
		g.refuseGit("unresolved-git-target", c.clause, c.dir)
	}
	if !(verb == "add" && plain && count <= 2 && len(s.others) == 0 && !c.config && !c.runs && !c.unresolved &&
		!s.wrapped && !s.repoint && c.gitDir+c.tree+c.env.dir+c.env.tree+c.env.index == "" && !c.env.other &&
		!g.argsRun(c.sub, c.args) && g.adoptedWorktree(c.dir, dst, name)) {
		g.checkTarget(dst, c.dir, follow)
	}
	g.gitSub = ""
}

func mainName(ref string) bool {
	return oneOf(ref, "refs/heads/main", "refs/heads/master", "main", "master")
}

func (g *guard) gitWrites(c *gitCall) {
	gitDir, tree := c.gitDir, c.tree
	if gitDir == "" {
		gitDir = c.env.dir
	}
	if tree == "" {
		tree = c.env.tree
	}
	if c.unresolved {
		g.refuseGit("unresolved-git-target", c.clause, c.dir)
	}
	where := c.dir
	if gitDir != "" {
		where = g.resolveGit(gitDir, c.dir)
		g.checkRepo(where, "git-dir "+gitDir)
	} else {
		g.checkRepo(where, "repo "+where)
	}
	switch c.sub {
	case "config":
		g.gitConfig(c, where)
	case "remote":
		if !oneOf(firstPlain(c.args), "update", "prune", "show") {
			g.checkOwner(where, "remote clause "+c.clause)
		}
	case "branch":
		g.gitBranch(c, where)
	case "update-ref", "symbolic-ref":
		g.gitRef(c, where)
	case "checkout", "switch":
		g.gitSwitch(c, where)
	}
	if tree != "" {
		g.checkRepo(g.resolveGit(tree, c.dir), "work-tree "+tree)
	}
	if index := c.env.index; index != "" {
		g.checkRepo(g.resolveGit(index, c.dir), "index-file "+index)
	}
}

func (g *guard) gitConfig(c *gitCall, where string) {
	scope, file := "", ""
	want := 0
	for _, a := range c.args {
		if want != 0 {
			if want == 1 {
				file = a
			}
			want = 0
			continue
		}
		switch {
		case oneOf(a, "--global", "--system", "--worktree"):
			scope = a
		case a == "-f" || a == "--file":
			want = 1
		case strings.HasPrefix(a, "-f"):
			file = a[2:]
		case strings.HasPrefix(a, "--file="):
			file = a[len("--file="):]
		case oneOf(a, "--blob", "--type", "--default", "--comment"):
			want = 2
		}
	}
	check := func(path, label string) { g.checkRepo(g.resolveGit(path, c.dir), label+path) }
	switch {
	case scope == "--global":
		if p := c.env.configGlobal; p != "" {
			check(p, "config --global (GIT_CONFIG_GLOBAL) ")
		}
	case scope == "--system":
		if p := c.env.system; p != "" {
			check(p, "config --system (GIT_CONFIG_SYSTEM) ")
		}
	case scope != "":
	case file != "":
		check(file, "config --file ")
	default:
		g.checkOwner(where, "config clause "+c.clause)
	}
}

func (g *guard) gitBranch(c *gitCall, where string) {
	danger, upstream, copies, moves, skip := false, false, false, false, false
	first, last := "", ""
	for _, a := range c.args {
		if skip {
			skip = false
			continue
		}
		switch {
		case a == "-u" || a == "--set-upstream-to":
			danger, upstream, skip = true, true, true
		case strings.HasPrefix(a, "-u"), strings.HasPrefix(a, "--set-upstream-to="), a == "--set-upstream", a == "--unset-upstream":
			danger, upstream = true, true
		case oneOf(a, "-M", "--move", "-m"):
			danger, copies, moves = true, true, true
		case a == "-C" || a == "--copy":
			danger, copies = true, true
		case a == "-c":
			copies = true
		case strings.HasPrefix(a, "--"):
			danger = danger || abbreviates("force", a)
		case strings.HasPrefix(a, "-"):
			danger = danger || shortHas(a, "ufmMC")
			if anyOf(a, "mM") {
				copies, moves = true, true
			}
			copies = copies || anyOf(a, "cC")
			if strings.Contains(a, "u") {
				danger, upstream = true, true
				skip = strings.HasSuffix(a, "u")
			}
		default:
			if first == "" {
				first = a
			}
			last = a
		}
	}
	target := first
	if upstream || copies {
		target = last
	}
	if danger && oneOf(target, "main", "master") {
		g.checkOwner(where, "branch clause "+c.clause)
	}
	if moves && danger && oneOf(first, "main", "master") {
		g.checkOwner(where, "branch clause "+c.clause+" (move source)")
	}
}

func (g *guard) gitRef(c *gitCall, where string) {
	skip := false
	for _, a := range c.args {
		switch {
		case skip:
			skip = false
		case a == "--stdin":
			g.checkOwner(where, c.sub+" --stdin clause "+c.clause)
			return
		case a == "-m":
			skip = true
		case strings.HasPrefix(a, "-"):
		case a == "refs/heads/main" || a == "refs/heads/master":
			g.checkOwner(where, c.sub+" clause "+c.clause)
			return
		default:
			return
		}
	}
}

func (g *guard) gitSwitch(c *gitCall, where string) {
	flag := "C"
	if c.sub == "checkout" {
		flag = "B"
	}
	check := func(name, how string) {
		if mainName(name) {
			g.checkOwner(where, c.sub+" "+how+" clause "+c.clause)
		}
	}
	want := false
	for _, a := range c.args {
		if want {
			want = false
			check(a, "-"+flag)
			continue
		}
		name, isForce := strings.CutPrefix(a, "--force-create=")
		switch {
		case isForce:
			check(name, "--force-create")
		case a == "--force-create":
			want = true
		case strings.HasPrefix(a, "--"):
		case strings.HasPrefix(a, "-") && strings.Contains(a, flag):
			if name = after(a, flag); name != "" {
				check(name, "-"+flag)
			} else {
				want = true
			}
		}
	}
}
