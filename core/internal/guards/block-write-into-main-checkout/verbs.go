package maincheckout

import (
	"strings"

	"himmel/core/internal/shell"
)

func (g *guard) verbArm(text string) {
	p := &g.place
	var stack []folder
	var restore func()
	for _, clause := range g.verbClauses(text) {
		g.chroot = ""
		if restore != nil {
			restore()
			restore = nil
		}
		switch clause {
		case subOpen:
			p.first, p.sure = false, false
			stack = append(stack, p.folder())
			continue
		case subClose:
			p.sure = false
			if n := len(stack); n > 0 {
				p.back(stack[n-1])
				stack = stack[:n-1]
			}
			continue
		}
		if g.isColon(clause) || !g.nonblank(clause) {
			continue
		}
		clause, piped := unpipe(clause)
		g.track(g.spaceRedirects(clause), piped)
		x := g.stripPrefix(clause)
		whole := g.spaceRedirects(x.start)
		if x.root != "" {
			g.rootModel(x.root, x.dir)
		}
		if x.dir != "" {
			cwd, unresolved := p.cwd, p.unresolved
			restore = func() { p.cwd, p.unresolved = cwd, unresolved }
			g.chdirModel(x.dir)
		}
		spaced := whole
		if x.rest != x.start {
			spaced = g.spaceRedirects(x.rest)
		}
		seen := g.verb(lowerASCII(x.rest), spaced)
		wrapLower := lowerASCII(x.start)
		if !seen && (g.matches(wrapPat, drop(wrapLower, `$'"\`)) || strings.Contains(wrapLower, "$'")) {
			g.shellBody(whole, "wrap")
		}
	}
}

func (g *guard) verb(lower, clause string) bool {
	is := func(p *shell.ERE) bool { return lower != "" && g.matches(p, lower) }
	lead := g.trimLeft(lower)
	switch {
	case is(armSedPat):
		g.sed(g.tokenize(clause))
	case is(armEvalPat):
		g.shellBody(clause, "eval")
		return true
	case is(armShellPat):
		g.shellBody(clause, "shc")
		return true
	case is(armInstallPat):
		if strings.HasPrefix(lead, "install") {
			g.install(g.tokenize(clause))
		} else {
			g.rsync(g.tokenize(clause))
		}
	case is(armDdPat):
		g.plainWords(g.tokenize(clause), func(w string) {
			if file, ok := strings.CutPrefix(w, "of="); ok {
				g.target(file, follow)
			}
		})
	case is(armCpPat):
		g.copyOrMove(g.tokenize(clause), strings.HasPrefix(lead, "mv"))
	case is(armRmPat):
		verb := "touch"
		if strings.HasPrefix(lead, "rm") {
			verb = "rm"
		} else if strings.HasPrefix(lead, "truncate") {
			verb = "truncate"
		}
		g.removeOrTouch(g.tokenize(clause), verb)
	case is(armTarPat):
		g.tar(g.tokenize(clause))
	case is(armTeePat):
		g.tee(g.tokenize(clause))
	case is(armLnPat):
		g.link(g.tokenize(clause))
	case is(armGitPat):
		g.checkCommit(clause, clause)
	case g.sourced && is(armPSWriterPat):
		g.checkFolder(g.place.cwd)
		g.checkFolder(g.cwd)
	}
	return false
}

func (g *guard) plainWords(words []string, f func(string)) {
	for i := 1; i < len(words); {
		if rest, _, ok := redirectOp(words[i]); ok {
			i = skipRedirect(i, rest)
			continue
		}
		f(words[i])
		i++
	}
}

func (g *guard) sed(words []string) {
	script, inPlace, links, dashes := false, false, false, false
	var files []string
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes || !strings.HasPrefix(t, "-"):
			files = append(files, t)
		case t == "--":
			dashes = true
		case oneOf(t, "-e", "--expression", "-f", "--file"):
			script = true
			i++
		case strings.HasPrefix(t, "-e"), strings.HasPrefix(t, "-f"):
			script = true
		case strings.HasPrefix(t, "--"):
			switch {
			case abbreviates("expression", t) || abbreviates("file", t):
				script = true
				if !strings.Contains(t, "=") {
					i++
				}
			case abbreviates("follow-symlinks", t):
				links = true
			case abbreviates("in-place", t):
				inPlace = true
			}
		default:
			if k := strings.IndexAny(t, "iefl"); k > 0 {
				switch t[k] {
				case 'i':
					inPlace = true
				case 'e', 'f':
					script = true
					if k == len(t)-1 {
						i++
					}
				}
			}
		}
	}
	if !inPlace {
		return
	}
	if !script && len(files) > 0 {
		files = files[1:]
	}
	mode := entry
	if links {
		mode = follow
	}
	for _, f := range files {
		g.target(f, mode)
	}
}

func (g *guard) install(words []string) {
	var ops []string
	dir := ""
	folders, dashes := false, false
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes:
			ops = append(ops, t)
		case t == "--":
			dashes = true
		case t == "-t" || t == "--target-directory":
			if i = optionValue(words, i); i < len(words) {
				dir = words[i]
			}
		case strings.HasPrefix(t, "-t"):
			dir = t[2:]
		case strings.HasPrefix(t, "--target-directory="):
			dir = after(t, "=")
		case t == "-d" || t == "--directory":
			folders = true
		case installValueSet.has(t):
			i = optionValue(words, i)
		case !strings.HasPrefix(t, "-"):
			ops = append(ops, t)
		}
	}
	switch {
	case dir != "":
		g.target(dir, follow)
	case folders:
		for _, o := range ops {
			g.target(o, follow)
		}
	default:
		g.lastOperand(ops)
	}
}

func (g *guard) rsync(words []string) {
	var ops []string
	dashes := false
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes:
			ops = append(ops, t)
		case t == "--":
			dashes = true
		case rsyncValueSet.has(t):
			i = optionValue(words, i)
		case !strings.HasPrefix(t, "-"):
			ops = append(ops, t)
		}
	}
	g.lastOperand(ops)
}

func (g *guard) lastOperand(ops []string) {
	if len(ops) < 2 {
		return
	}
	dst := ops[len(ops)-1]
	if !g.drive(dst) && (strings.HasPrefix(dst, "rsync://") || strings.Contains(before(dst, "/"), ":")) {
		return
	}
	g.target(dst, follow)
}

func (g *guard) checkOperand(abs, raw, cwd, mode string) {
	if abs != "" {
		g.checkAbs(abs, raw, mode)
	} else {
		g.checkGlob(raw, cwd)
	}
}

func (g *guard) copyOrMove(words []string, move bool) {
	var ops []string
	dir := ""
	noDir, remove, force, dashes := false, false, false, false
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes || !strings.HasPrefix(t, "-"):
			ops = append(ops, t)
		case t == "--":
			dashes = true
		default:
			o := scanCopyOption(t)
			if o.dir != "" {
				dir = o.dir
			}
			noDir = noDir || o.noDir
			remove = remove || o.remove
			force = force || o.force
			if o.wantDir {
				if i = optionValue(words, i); i < len(words) {
					dir = words[i]
				}
			}
		}
	}
	noDir = noDir && move
	remove = remove && !move
	force = force && !move
	inside := follow
	switch {
	case move || remove:
		inside = entry
	case force:
		inside = both
	}
	source := func(raw string) string {
		if move {
			g.guardCd(raw, entry)
		}
		abs, _ := g.resolved(raw, g.place.cwd)
		if move {
			g.checkOperand(abs, raw, g.place.cwd, operandMode(raw, entry))
		}
		return abs
	}
	child := func(dst, src, raw string) {
		if src != "" && dst != "" {
			g.checkAbs(strings.TrimSuffix(dst, "/")+"/"+base(src), raw, inside)
		}
	}
	if dir != "" {
		for _, from := range g.bases() {
			g.guardCd(dir, follow)
			dst, _ := g.resolved(dir, from)
			g.checkOperand(dst, dir, from, follow)
			for _, o := range ops {
				child(dst, source(o), dir)
			}
		}
		return
	}
	n := len(ops)
	if n < 2 {
		return
	}
	raw := ops[n-1]
	for _, from := range g.bases() {
		dst, _ := g.resolved(raw, from)
		isDir := false
		mode := follow
		if dst != "" {
			isDir = !noDir && g.isDir(dst)
			switch {
			case noDir, !isDir && (move || remove):
				mode = operandMode(raw, entry)
			case !isDir && force:
				mode = both
			}
		}
		g.checkOperand(dst, raw, from, mode)
		g.guardCd(raw, mode)
		for _, o := range ops[:n-1] {
			src := source(o)
			switch {
			case src == "" || dst == "" || noDir:
			case isDir:
				child(dst, src, raw)
			default:
				g.checkAbs(dst, raw, mode)
			}
		}
	}
}

func (g *guard) bases() []string {
	if g.place.cwd == g.cwd {
		return []string{g.cwd}
	}
	return []string{g.place.cwd, g.cwd}
}

func (g *guard) removeOrTouch(words []string, verb string) {
	mode := follow
	if verb == "rm" {
		mode = entry
	}
	dashes := false
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes || !strings.HasPrefix(t, "-"):
			g.target(t, mode)
		case t == "--":
			dashes = true
		case oneOf(t, "-s", "--size", "-r", "--reference"):
			if verb == "truncate" {
				i++
			}
		}
	}
}

func (g *guard) tar(words []string) {
	extract := false
	var dirs []string
	word := func(i int) (string, bool) {
		if i < len(words) {
			return words[i], true
		}
		return "", false
	}
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case t == "--directory":
			i++
			if d, ok := word(i); ok {
				dirs = append(dirs, d)
			}
		case strings.HasPrefix(t, "--directory="):
			dirs = append(dirs, after(t, "="))
		case t == "--file":
			i++
		case t == "--extract" || t == "--get":
			extract = true
		case strings.HasPrefix(t, "--"):
		case len(t) > 1 && t[0] == '-':
			k := strings.IndexAny(t, tarValueLetters)
			if k < 0 {
				extract = extract || strings.Contains(t, "x")
				break
			}
			extract = extract || strings.Contains(t[:k], "x")
			v := t[k+1:]
			if v == "" {
				i++
				v, _ = word(i)
			}
			if t[k] == 'C' && v != "" {
				dirs = append(dirs, v)
			}
		case i == 1 && g.onlyLetters(t):
			for k := range len(t) {
				if t[k] == 'x' {
					extract = true
				} else if strings.IndexByte(tarValueLetters, t[k]) >= 0 {
					i++
					if d, ok := word(i); ok && t[k] == 'C' {
						dirs = append(dirs, d)
					}
				}
			}
		}
	}
	if !extract {
		return
	}
	dir := ""
	for _, d := range dirs {
		if dir == "" || anchored(d) {
			dir = d
		} else {
			dir += "/" + d
		}
		g.target(dir, follow)
	}
}

func (g *guard) onlyLetters(s string) bool {
	for i := 0; i < len(s); {
		c := g.ch(s, i)
		if !g.letter(c) {
			return false
		}
		i += len(c)
	}
	return true
}

func (g *guard) tee(words []string) {
	dashes := false
	g.plainWords(words, func(w string) {
		switch {
		case !dashes && w == "--":
			dashes = true
		case dashes || !strings.HasPrefix(w, "-"):
			g.target(w, follow)
		}
	})
}

func (g *guard) link(words []string) {
	var ops []string
	dir := ""
	noDir, dashes := false, false
	for i := 1; i < len(words); i++ {
		t := words[i]
		if rest, _, ok := redirectOp(t); ok {
			i = skipRedirect(i, rest) - 1
			continue
		}
		switch {
		case dashes || !strings.HasPrefix(t, "-"):
			ops = append(ops, t)
		case t == "--":
			dashes = true
		default:
			o := scanCopyOption(t)
			if o.dir != "" {
				dir = o.dir
			}
			noDir = noDir || o.noDir || o.noDeref
			if o.wantDir {
				if i = optionValue(words, i); i < len(words) {
					dir = words[i]
				}
			}
		}
	}
	raw := dir
	if raw == "" {
		if len(ops) < 2 {
			return
		}
		raw = ops[len(ops)-1]
		ops = ops[:len(ops)-1]
	}
	if raw == "" {
		return
	}
	for _, from := range g.bases() {
		dst, _ := g.resolved(raw, from)
		if dst == "" {
			g.guardCd(raw, follow)
			g.checkGlob(raw, from)
			continue
		}
		if dir == "" && (noDir || !g.isDir(dst)) {
			mode := operandMode(raw, entry)
			g.guardCd(raw, mode)
			g.checkAbs(dst, raw, mode)
			continue
		}
		g.guardCd(raw, follow)
		g.checkAbs(dst, raw, follow)
		for _, o := range ops {
			if src, _ := g.resolved(o, g.place.cwd); src != "" {
				g.checkAbs(strings.TrimSuffix(dst, "/")+"/"+base(src), raw, entry)
			}
		}
	}
}
