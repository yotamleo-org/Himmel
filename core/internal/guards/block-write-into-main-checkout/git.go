package maincheckout

import (
	"slices"
	"strings"
)

type gitEnv struct {
	dir, tree, index     string
	configGlobal, system string
	config, runs, other  bool
}

func (e *gitEnv) clear() {
	e.dir, e.tree, e.index, e.configGlobal, e.system = "", "", "", "", ""
}

type gitState struct {
	cwd        string
	unresolved bool
	others     []string
	trying     bool
	env        gitEnv
	repoint    bool
	network    bool
	jailed     bool
	wrapped    bool
	wrapRuns   bool
	xargs      bool
	injected   bool
	unpackOK   bool
}

func (g *guard) gitArm(text string) {
	s := &gitState{cwd: g.cwd}
	g.gitRun = s
	text = chomp(text)
	if strings.Contains(text, "archive") {
		s.unpackOK = g.unpacksToTemp(text)
	}
	for _, clause := range g.verbClauses(text) {
		if !g.nonblank(clause) || clause == subOpen || clause == subClose || g.isColon(clause) {
			continue
		}
		clause, _ = unpipe(clause)
		for _, part := range strings.Split(g.spaceRedirects(clause), "`") {
			g.gitClause(part)
		}
	}
}

func (g *guard) longIs(a, name string, least int) bool {
	p, ok := strings.CutPrefix(a, "--")
	if !ok || p == "" {
		return false
	}
	p = before(p, "=")
	return len(p) >= least && strings.HasPrefix(name, p)
}

func shortHas(a, letters string) bool {
	return len(a) > 1 && a[0] == '-' && a[1] != '-' && strings.ContainsAny(a[1:], letters)
}

func optValue(a string) (string, bool) {
	_, v, ok := strings.Cut(a, "=")
	return v, ok
}

func (g *guard) gitPush(clause, dir string, unresolved bool, args []string) {
	refuse := func(target string) { g.deny("unresolved-git-target", target, dir, "") }
	var dests []string
	want := ""
	positions := 0
	dashes := false
	for _, a := range args {
		switch {
		case want != "":
			if want == "repo" {
				dests = append(dests, a)
			}
			want = ""
		case dashes || !strings.HasPrefix(a, "-"):
			if positions == 0 {
				dests = append(dests, a)
			}
			positions++
		case a == "--":
			dashes = true
		case g.longIs(a, "receive-pack", 3) || g.longIs(a, "exec", 2):
			refuse(clause)
		case g.longIs(a, "repo", 3):
			if v, ok := optValue(a); ok {
				dests = append(dests, v)
			} else {
				want = "repo"
			}
		case a == "-o", g.longIs(a, "push-option", 2) && !strings.Contains(a, "="):
			want = "skip"
		}
	}
	for _, d := range dests {
		p := ""
		drive := g.letter(g.ch(d, 0)) && g.drive(d)
		switch {
		case strings.HasPrefix(d, "file://"):
			p = d[len("file://"):]
		case strings.Contains(d, "::"):
			refuse(d)
		case strings.Contains(d, "://"):
		case drive:
			p = d
		case !strings.Contains(before(d, "/"), ":"):
			if !g.remoteName(d) || g.isDir(dir+"/"+d) {
				p = d
			}
		}
		if p == "" {
			continue
		}
		first := g.ch(p, 0)
		rooted := p[0] == '/' || g.letter(first) && at(p, len(first)) == ':'
		if !rooted && unresolved {
			refuse(d)
		}
		r, ok := g.resolved(p, dir)
		if !ok {
			refuse(d)
		}
		g.checkRepo(r, "push destination "+d)
	}
}

func (g *guard) configKey(entry string) {
	if repointKeySet.has(lowerASCII(before(entry, "="))) {
		g.gitRun.repoint = true
	}
}

func configSafe(entry string, unknown bool) bool {
	v, _ := optValue(entry)
	if unknown {
		v = "$"
	}
	key := lowerASCII(before(entry, "="))
	switch {
	case safeConfigSet.has(key):
		return true
	case key == "core.pager":
		return pagerSet.has(v)
	case strings.HasPrefix(key, "pager."):
		return pagerSwitchSet.has(v) || pagerSet.has(v)
	}
	return false
}

func (g *guard) envRuns(assign string) bool {
	name, v, ok := strings.Cut(assign, "=")
	if !ok {
		v = assign
	}
	v = g.unquote(v)
	switch {
	case name == "GIT_PAGER" || name == "PAGER":
		return !pagerSet.has(v)
	case name == "GIT_CONFIG_GLOBAL" || name == "GIT_CONFIG_SYSTEM":
		return v != "/dev/null"
	case strings.HasPrefix(name, "GIT_CONFIG_KEY_"):
		return !configSafe(v, true)
	case name == "GIT_ALLOW_PROTOCOL":
		return strings.Contains(v, "ext")
	}
	return envProgramSet.has(name)
}

func (g *guard) argsRun(sub string, args []string) bool {
	skip := false
	for _, a := range args {
		if skip {
			skip = false
			continue
		}
		if oneOf(sub, "ls-remote", "fetch", "pull") && strings.HasPrefix(a, "ext::") {
			return true
		}
		switch a {
		case "--":
			if sub != "ls-remote" {
				return false
			}
			continue
		case "--ext-diff", "--textconv":
			return true
		}
		long := strings.HasPrefix(a, "--")
		switch {
		case sub == "ls-remote" && long:
			if g.longIs(a, "upload-pack", 1) || g.longIs(a, "exec", 3) {
				return true
			}
		case sub == "cat-file" && long:
			if g.longIs(a, "filters", 2) || g.longIs(a, "textconv", 1) {
				return true
			}
		case sub == "grep" && long:
			if g.longIs(a, "open-files-in-pager", 2) || g.longIs(a, "textconv", 5) {
				return true
			}
			skip = !strings.Contains(a, "=") && (g.longIs(a, "max-depth", 5) || g.longIs(a, "context", 3) ||
				g.longIs(a, "after-context", 2) || g.longIs(a, "before-context", 2) ||
				g.longIs(a, "threads", 2) || g.longIs(a, "max-count", 5))
		case sub == "grep" && strings.HasPrefix(a, "-"):
			if i := strings.IndexAny(a, "OefABCm"); i > 0 {
				if a[i] == 'O' {
					return true
				}
				skip = i == len(a)-1
			}
		}
	}
	return false
}

func (g *guard) remoteName(s string) bool {
	return s != "" && s[0] != '.' && g.onlyChars(s, "._-")
}

func (g *guard) tarToTemp(clause string) bool {
	words := g.tokenize(clause)
	if len(words) < 2 || !tarNameSet.has(words[0]) {
		return false
	}
	extract, placed := false, false
	want := ""
	for i := 1; i < len(words); i++ {
		t := words[i]
		if want == "" {
			if d, ok := strings.CutPrefix(t, "--directory="); ok {
				t, want = d, "dir"
			} else if d, ok := strings.CutPrefix(t, "-C"); ok && d != "" {
				t, want = d, "dir"
			}
		}
		if want == "dir" {
			if !strings.HasPrefix(t, "/tmp/") || !g.onlyChars(t, "_./+@%,:-") || strings.Contains(t, "/../") ||
				strings.HasSuffix(t, "/..") || strings.Contains(t, "/./") || strings.HasSuffix(t, "/.") {
				return false
			}
			p := t
			for p != "" && !g.isDir(p) {
				p = shortDir(p)
			}
			if p == "" {
				p = "/"
			}
			real, ok := g.enterPhysical(p)
			if !ok || !oneOf(real, "/tmp", "/private/tmp") && !strings.HasPrefix(real, "/tmp/") && !strings.HasPrefix(real, "/private/tmp/") {
				return false
			}
			if g.verdictOf(real).code != 0 {
				return false
			}
			placed = true
			want = ""
			continue
		}
		if want == "file" {
			if t != "-" {
				return false
			}
			want = ""
			continue
		}
		strip, isStrip := strings.CutPrefix(t, "--strip-components=")
		switch {
		case t == "-C" || t == "--directory":
			want = "dir"
		case t == "-f" || t == "--file":
			want = "file"
		case t == "--file=-", tarFlagSet.has(t):
		case t == "-x" || t == "--extract" || t == "--get":
			extract = true
		case isStrip && (len(strip) == 1 || len(strip) == 2) && strings.Trim(strip, "0123456789") == "":
		case len(t) > 1 && t[0] == '-' && strings.IndexByte("xvzjJpokm", t[1]) >= 0:
			if strings.Contains(t, "x") {
				extract = true
			}
			if short, ok := strings.CutSuffix(t, "f"); ok {
				t, want = short, "file"
			}
			if strings.Trim(t, "-xvzjJpokm") != "" {
				return false
			}
		default:
			return false
		}
	}
	return want == "" && extract && placed
}

func (g *guard) onlyReads(clause string) bool {
	words := g.tokenize(clause)
	if len(words) == 0 || !sinkSet.has(words[0]) {
		return false
	}
	return !slices.ContainsFunc(words, func(w string) bool { return anyOf(w, `<>&'"\`) })
}

func (g *guard) unpacksToTemp(text string) bool {
	if g.getenv("TAR_OPTIONS") != "" || extractNoSet.has(text) {
		return false
	}
	pipe := strings.Contains(strings.ReplaceAll(text, "||", ""), "|")
	for _, clause := range g.splitClauses(text, false) {
		clause = strings.TrimPrefix(clause, pipeMark)
		lead := g.trimLeft(clause)
		if lead == "" || g.isColon(clause) {
			continue
		}
		if pipe {
			if g.firstWord(lead) == "git" || g.onlyReads(clause) {
				continue
			}
			if !g.tarToTemp(clause) {
				return false
			}
			continue
		}
		if lead == "." || strings.HasPrefix(lead, ". ") || strings.HasPrefix(lead, ".\t") {
			return false
		}
		if g.matches(extractPat, lowerASCII(clause)) && !g.tarToTemp(clause) {
			return false
		}
	}
	return true
}

func (g *guard) gitReads(sub string, args []string) bool {
	first := ""
	if len(args) > 0 {
		first = args[0]
	}
	plain := 0
	skip := false
	switch sub {
	case "archive":
		return g.archiveReads(args)
	case "stash", "notes":
		return oneOf(first, "list", "show")
	case "bundle":
		return oneOf(first, "list-heads", "verify")
	case "reflog":
		return !oneOf(first, "expire", "delete", "drop", "write")
	case "submodule":
		return oneOf(first, "status", "summary")
	case "bisect":
		return oneOf(first, "log", "view", "visualize")
	case "tag":
		for _, a := range args {
			switch {
			case tagReadSet.has(a), shortHas(a, "lv"):
				return true
			case !strings.HasPrefix(a, "-"):
				plain++
			}
		}
		return plain == 0
	case "remote":
		for _, a := range args {
			switch a {
			case "-v", "--verbose":
			case "show", "get-url":
				return true
			default:
				return false
			}
		}
		return true
	case "branch":
		for _, a := range args {
			switch {
			case branchWriteSet.has(a):
				return false
			case branchReadSet.has(a):
				return true
			case shortHas(a, "utfmMcCdD"):
				return false
			case !strings.HasPrefix(a, "-"):
				plain++
			}
		}
		return plain == 0
	case "symbolic-ref":
		for _, a := range args {
			switch {
			case skip:
				skip = false
			case shortHas(a, "d") || a == "--delete":
				return false
			case a == "-m":
				skip = true
			case !strings.HasPrefix(a, "-"):
				plain++
			}
		}
		return plain <= 1
	case "config":
		if oneOf(first, "get", "list") {
			return true
		}
		if oneOf(first, "set", "unset", "rename-section", "remove-section", "edit") {
			return false
		}
		for _, a := range args {
			switch {
			case skip:
				skip = false
			case shortHas(a, "e"):
				return false
			case configReadSet.has(a):
				return true
			case configSetSet.has(a):
				return false
			case configSkipSet.has(a):
				skip = true
			case !strings.HasPrefix(a, "-"):
				plain++
			}
		}
		return plain <= 1
	case "fetch":
		for _, a := range args {
			switch {
			case strings.HasPrefix(a, "--"):
				if g.longIs(a, "update-head-ok", 2) || g.longIs(a, "upload-pack", 2) || g.longIs(a, "refmap", 3) {
					return false
				}
			case strings.HasPrefix(a, "-"):
				if shortHas(a, "u") {
					return false
				}
			default:
				plain++
				if plain == 1 && !g.remoteName(a) || plain > 1 && strings.Contains(a, ":") {
					return false
				}
			}
		}
		return true
	case "pull":
		return g.pullReads(args)
	}
	return gitReadSet.has(sub)
}

func (g *guard) archiveReads(args []string) bool {
	format, out := "", ""
	want := ""
	for _, a := range args {
		if want != "" {
			if want == "format" {
				format = a
			} else {
				out = a
			}
			want = ""
			continue
		}
		v, has := optValue(a)
		switch {
		case g.longIs(a, "exec", 1) || g.longIs(a, "remote", 1):
			return false
		case g.longIs(a, "format", 1):
			if has {
				format = v
			} else {
				want = "format"
			}
		case g.longIs(a, "output", 1):
			if has {
				out = v
			} else {
				want = "out"
			}
		case strings.HasPrefix(a, "--"):
		case a == "-o":
			want = "out"
		case strings.HasPrefix(a, "-") && strings.Contains(a, "o"):
			return false
		}
	}
	if want != "" || format != "" && format != "tar" || format == "" && out != "" && !strings.HasSuffix(out, ".tar") {
		return false
	}
	return g.gitRun.unpackOK
}

func (g *guard) pullReads(args []string) bool {
	var names []string
	fast := false
	for _, a := range args {
		switch {
		case a == "--ff-only":
			fast = true
		case pullFlagSet.has(a):
		case strings.HasPrefix(a, "-"):
			return false
		default:
			if names = append(names, a); len(names) > 2 {
				return false
			}
		}
	}
	names = append(names, "", "")
	return fast && (names[0] == "" || g.remoteName(names[0])) && oneOf(names[1], "", "main", "master")
}

func (g *guard) checkRepo(path, label string) {
	canon, ok := g.canon(path, true)
	if !ok || canon == "" {
		g.deny("cannot-canonicalise", label, path, "")
	}
	root, ok := g.repoRoot(canon)
	if !ok || root == "" {
		return
	}
	if g.sourced && g.gitSub == "commit" {
		g.checkFolder(root)
	} else {
		g.checkCanon(root, label, path)
	}
}

func (g *guard) checkOwner(dir, label string) {
	canon, ok := g.canon(dir, true)
	if !ok {
		return
	}
	root, ok := g.repoRoot(canon)
	if !ok || root == "" {
		return
	}
	if owner, ok := g.primaryRoot(root); ok && owner != "" {
		g.checkRepo(owner, label)
	}
}

func (g *guard) gitWrapped(clause, cwd string, unresolved bool, envPaths string, runs bool) {
	s := g.gitRun
	if s.wrapped {
		return
	}
	p := g.stripPrefix(clause)
	words := g.tokenize(p.rest)
	if len(words) == 0 {
		return
	}
	command := ""
	usesXargs, amid, injected := false, false, false
	switch strings.TrimSuffix(lowerASCII(base(g.unquote(words[0]))), ".exe") {
	case "git":
		if p.rest == p.start {
			return
		}
		command = p.rest
	case "xargs":
		var ok bool
		if command, amid, injected, ok = g.xargsGit(words); !ok {
			return
		}
		usesXargs = true
	default:
		return
	}
	assigns := clause[:len(clause)-len(p.start)]
	stripped := p.start[:len(p.start)-len(p.rest)]
	unknown := unresolved || amid || strings.Contains(stripped, "GIT_")
	for _, t := range g.tokenize(stripped) {
		if t = g.unquote(t); g.assignment(t) && g.envRuns(t) {
			runs = true
		}
	}
	if envPaths != "" && g.mentionsEnv(" "+stripped+" ") {
		unknown = true
	}
	if p.dir != "" {
		if r, ok := g.resolved(p.dir, cwd); ok {
			cwd = r
		} else {
			unknown = true
		}
	}
	savedCwd, savedUnresolved := s.cwd, s.unresolved
	s.cwd, s.unresolved = cwd, unknown
	s.wrapped, s.injected, s.wrapRuns = true, injected, runs
	if usesXargs {
		s.xargs = true
	}
	g.gitClause(assigns + " " + command)
	s.wrapped, s.xargs, s.injected, s.wrapRuns = false, false, false, false
	s.cwd, s.unresolved = savedCwd, savedUnresolved
}

func (g *guard) mentionsEnv(s string) bool {
	for i := 0; ; i++ {
		n := strings.Index(s[i:], "env")
		if n < 0 {
			return false
		}
		i += n
		prev := g.lastChar(s[:i])
		if (prev == "/" || g.isSpace(prev)) && g.isSpace(g.ch(s, i+3)) {
			return true
		}
	}
}

func (g *guard) xargsGit(words []string) (command string, amid, injected, ok bool) {
	mark := ""
	start := 0
	for k := 1; k < len(words); k++ {
		t := g.unquote(words[k])
		switch {
		case t == "-I":
			k++
			if mark = ""; k < len(words) {
				mark = g.unquote(words[k])
			}
			continue
		case strings.HasPrefix(t, "-I"):
			mark = t[2:]
		case t == "-i" || t == "--replace":
			mark = "{}"
		case strings.HasPrefix(t, "-i"):
			mark = t[2:]
		case strings.HasPrefix(t, "--replace="):
			mark = t[len("--replace="):]
		}
		if strings.TrimSuffix(lowerASCII(base(t)), ".exe") == "git" {
			start = k
			break
		}
	}
	if start == 0 {
		return "", false, false, false
	}
	const (
		atGit = iota
		atOption
		atArgument
		atOptionValue
		atOutput
		atPaths
	)
	state := atGit
	var b strings.Builder
	for i := start; i < len(words); i++ {
		t := words[i]
		held := mark != "" && strings.Contains(t, mark)
		switch {
		case state == atPaths:
		case state != atArgument || strings.HasPrefix(t, "--output"):
			amid = amid || held
		case held:
			injected = true
		}
		switch state {
		case atGit:
			state = atOption
		case atOption:
			if u := g.unquote(t); gitValueSet.has(u) {
				state = atOptionValue
			} else if !strings.HasPrefix(u, "-") {
				state = atArgument
			}
		case atOptionValue:
			state = atOption
		case atOutput:
			state = atArgument
		case atArgument:
			switch g.unquote(t) {
			case "--output":
				state = atOutput
			case "--", "--end-of-options":
				last := g.unquote(words[i-1])
				if strings.HasPrefix(last, "-") && strings.Contains(last, "=") || last != "" && last[0] != '-' {
					state = atPaths
				}
			}
		}
		b.WriteString(t)
		b.WriteByte(' ')
	}
	if mark == "" && state != atPaths {
		injected = true
	}
	return b.String(), amid, injected, true
}

func (g *guard) adoptedWorktree(dir, dst, name string) bool {
	if oneOf(name, "", "main", "master") || name[0] == '-' || strings.Contains(name, "..") || strings.Contains(name, "//") ||
		strings.HasSuffix(name, "/") || !g.onlyChars(name, "._/+-") {
		return false
	}
	if !strings.HasPrefix(dst, "/") || !g.onlyChars(dst, "._/+-") || strings.Contains(dst, "//") || strings.Contains(dst, "/./") ||
		strings.Contains(dst, "/../") || strings.HasSuffix(dst, "/.") || strings.HasSuffix(dst, "/..") || strings.HasSuffix(dst, "/") {
		return false
	}
	canon, ok := g.canon(dir, true)
	if !ok {
		return false
	}
	root, ok := g.repoRoot(canon)
	if !ok || root == "" || root != canon {
		return false
	}
	leaf, ok := strings.CutPrefix(dst, root+"/.claude/worktrees/")
	if !ok || leaf == "" || strings.Contains(leaf, "/") || leaf[0] == '.' || leaf != strings.ReplaceAll(name, "/", "+") {
		return false
	}
	if c, _ := g.canon(dst, true); c != root+"/.claude/worktrees/"+leaf {
		return false
	}
	_, rc := g.run(g.env, "bash", g.scripts+"/../handover/chief-kit/adopted-primary.sh", root)
	return rc == 0
}

func (g *guard) gitAlternatives(clause string) {
	s := g.gitRun
	if s.trying || len(s.others) == 0 {
		return
	}
	savedCwd, savedUnresolved := s.cwd, s.unresolved
	s.trying = true
	for _, list := range slices.Clone(s.others) {
		for _, dir := range strings.Split(list, "\n") {
			if dir != "" {
				s.cwd, s.unresolved = dir, false
				g.gitClause(clause)
			}
		}
	}
	s.cwd, s.unresolved = savedCwd, savedUnresolved
	s.trying = false
}
