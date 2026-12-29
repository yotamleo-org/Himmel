package maincheckout

import (
	"slices"
	"strings"
)

func longIs(full, t string) bool {
	n, ok := strings.CutPrefix(t, "--")
	if !ok {
		return false
	}
	if n == "" {
		panic(astFault{})
	}
	n = before(n, "=")
	return n != "" && strings.HasPrefix(full, n)
}

func (e *astEngine) sed(a []*operand, st astState) []astRecord {
	var bare []*operand
	ended, script, links, inPlace := false, false, false, false
	for i := 0; i < len(a); i++ {
		t := a[i].text()
		switch {
		case ended:
			bare = append(bare, a[i])
		case t == "--":
			ended = true
		case oneOf(t, "-e", "--expression", "-f", "--file"):
			script = true
			i++
		case astSedValue.MatchString(t):
			script = true
		case strings.HasPrefix(t, "--"):
			switch {
			case longIs("expression", t), longIs("file", t):
				script = true
				if !strings.Contains(t, "=") {
					i++
				}
			case longIs("follow-symlinks", t):
				links = true
			case longIs("in-place", t):
				inPlace = true
			}
		case strings.HasPrefix(t, "-") && t != "-":
			k := strings.IndexAny(t, "iefl")
			switch {
			case k < 0 || t[k] == 'l':
			case t[k] == 'i':
				inPlace = true
			default:
				script = true
				if k == len(t)-1 {
					i++
				}
			}
		default:
			bare = append(bare, a[i])
		}
	}
	if !inPlace {
		return nil
	}
	if !script && len(bare) > 0 {
		bare = bare[1:]
	}
	if links {
		return e.targets(bare, follow, st)
	}
	return e.targets(bare, entry, st)
}

func (e *astEngine) tee(a []*operand, st astState) []astRecord {
	var out []astRecord
	ended := false
	for _, o := range a {
		t := o.text()
		switch {
		case !ended && t == "--":
			ended = true
		case !ended && strings.HasPrefix(t, "-"):
		default:
			out = append(out, e.target(o, follow, st)...)
		}
	}
	return out
}

func (e *astEngine) remove(verb string, a []*operand, st astState) []astRecord {
	mode := follow
	if verb == "rm" {
		mode = entry
	}
	var out []astRecord
	ended := false
	for i := 0; i < len(a); i++ {
		t := a[i].text()
		switch {
		case ended:
			out = append(out, e.target(a[i], mode, st)...)
		case t == "--":
			ended = true
		case verb == "truncate" && oneOf(t, "-s", "--size", "-r", "--reference"):
			i++
		case strings.HasPrefix(t, "-"):
		default:
			out = append(out, e.target(a[i], mode, st)...)
		}
	}
	return out
}

type copyArgs struct {
	ops, sources            []*operand
	dest                    *operand
	isDir                   bool
	plainDest, keepLink     bool
	removes, force, hasDest bool
}

func scanCopy(a []*operand) copyArgs {
	var c copyArgs
	var dir *operand
	ended := false
	for i := 0; i < len(a); i++ {
		o := a[i]
		t := o.text()
		switch {
		case ended:
			c.ops = append(c.ops, o)
		case t == "--":
			ended = true
		case !strings.HasPrefix(t, "-") || t == "-":
			c.ops = append(c.ops, o)
		case strings.HasPrefix(t, "--"):
			switch {
			case longIs("no-target-directory", t):
				c.plainDest = true
			case longIs("no-dereference", t):
				c.keepLink = true
			case longIs("remove-destination", t):
				c.removes = true
			case longIs("force", t):
				c.force = true
			case longIs("target-directory", t):
				if _, v, _ := strings.Cut(t, "="); v != "" {
					dir = o.tail(len([]rune(t)) - len([]rune(v)))
				} else {
					i++
					dir = operandAt(a, i)
				}
			}
		case astDash.MatchString(t):
			flags := []rune(t[1:])
			k := slices.Index(flags, 't')
			head := flags
			if k >= 0 {
				head = flags[:k]
			}
			c.plainDest = c.plainDest || slices.Contains(head, 'T')
			c.keepLink = c.keepLink || slices.Contains(head, 'n')
			c.force = c.force || slices.Contains(head, 'f')
			switch {
			case k < 0:
			case k < len(flags)-1:
				dir = o.tail(k + 2)
			default:
				i++
				dir = operandAt(a, i)
			}
		}
	}
	switch last := len(c.ops) - 1; {
	case dir != nil:
		c.dest, c.sources, c.isDir, c.hasDest = dir, c.ops, true, true
	case last >= 1:
		c.dest, c.sources, c.hasDest = c.ops[last], c.ops[:last], true
	}
	return c
}

func (e *astEngine) into(c copyArgs, childMode, nameMode string, st astState) []astRecord {
	d := c.dest
	if !d.plain() || d.value == "" || control(d.value) {
		return e.target(d, follow, st)
	}
	if !isAbs(d.value) && st.unres {
		return denies("unresolved-cd", d.raw, d.value)
	}
	var names []string
	for _, s := range c.sources {
		if s.plain() {
			n, ok := lastPart(s.value)
			if !ok {
				n = "null"
			}
			names = append(names, n)
		}
	}
	isDir := "0"
	if c.isDir {
		isDir = "1"
	}
	var out []astRecord
	for _, p := range e.absolute(d.value, st) {
		out = append(out, astRecord{kind: "dird", fields: append([]string{p, d.raw, isDir, follow, childMode, nameMode}, names...)})
	}
	return out
}

func (e *astEngine) copy(verb string, a []*operand, st astState) []astRecord {
	c := scanCopy(a)
	if !c.hasDest {
		return nil
	}
	var out []astRecord
	moves := verb == "mv"
	if moves {
		out = e.targets(c.sources, entry, st)
		if c.plainDest && !c.isDir {
			return append(out, e.target(c.dest, entry, st)...)
		}
	}
	child, name := follow, follow
	switch {
	case moves || c.removes:
		child, name = entry, followed(c.dest.text(), entry)
	case c.force:
		child, name = both, both
	}
	return append(out, e.into(c, child, name, st)...)
}

func (e *astEngine) link(a []*operand, st astState) []astRecord {
	c := scanCopy(a)
	switch {
	case !c.hasDest:
		return nil
	case (c.plainDest || c.keepLink) && !c.isDir:
		return e.target(c.dest, entry, st)
	}
	return e.into(c, entry, followed(c.dest.text(), entry), st)
}

func (e *astEngine) install(a []*operand, st astState) []astRecord {
	var ops []*operand
	var dir *operand
	ended, folders := false, false
	for i := 0; i < len(a); i++ {
		o := a[i]
		t := o.text()
		switch {
		case ended:
			ops = append(ops, o)
		case t == "--":
			ended = true
		case astInstallDir.MatchString(t):
			dir = o.tail(2)
		case t == "-t" || t == "--target-directory":
			i++
			dir = operandAt(a, i)
		case strings.HasPrefix(t, "--target-directory="):
			dir = o.tail(19)
		case t == "-d" || t == "--directory":
			folders = true
		case installValueSet.has(t):
			i++
		case strings.HasPrefix(t, "-"):
		default:
			ops = append(ops, o)
		}
	}
	switch {
	case dir != nil:
		return e.target(dir, follow, st)
	case folders:
		return e.targets(ops, follow, st)
	case len(ops) >= 2:
		return e.target(ops[len(ops)-1], follow, st)
	}
	return nil
}

func (e *astEngine) rsync(a []*operand, st astState) []astRecord {
	var ops []*operand
	ended := false
	for i := 0; i < len(a); i++ {
		t := a[i].text()
		switch {
		case ended:
			ops = append(ops, a[i])
		case t == "--":
			ended = true
		case rsyncValueSet.has(t):
			i++
		case strings.HasPrefix(t, "-"):
		default:
			ops = append(ops, a[i])
		}
	}
	if len(ops) < 2 {
		return nil
	}
	d := ops[len(ops)-1]
	v := d.shown()
	drive := isAbs(v) && v[0] != '/'
	if !drive {
		if v == "" {
			panic(astFault{})
		}
		if strings.HasPrefix(v, "rsync://") || strings.Contains(before(v, "/"), ":") {
			return nil
		}
	}
	return e.target(d, follow, st)
}

func (e *astEngine) dd(a []*operand, st astState) []astRecord {
	var out []astRecord
	for _, o := range a {
		v := o.prefix
		if o.lit {
			v = o.value
		}
		if strings.HasPrefix(v, "of=") {
			out = append(out, e.target(o.tail(3), follow, st)...)
		}
	}
	return out
}

func (e *astEngine) tar(a []*operand, st astState) []astRecord {
	var dirs []*operand
	var file *operand
	extracts, creates := false, false
	flags := func(s []rune) {
		extracts = extracts || slices.Contains(s, 'x')
		creates = creates || slices.ContainsFunc(s, func(r rune) bool { return strings.ContainsRune("cruA", r) })
	}
	valued := func(r rune) bool { return strings.ContainsRune(tarValueLetters, r) }
	take := func(letter rune, o *operand) {
		if o == nil {
			return
		}
		switch letter {
		case 'C':
			dirs = append(dirs, o)
		case 'f':
			file = o
		}
	}
	for i := 0; i < len(a); i++ {
		o := a[i]
		t := o.text()
		switch {
		case t == "--directory":
			i++
			take('C', operandAt(a, i))
		case strings.HasPrefix(t, "--directory="):
			dirs = append(dirs, o.tail(12))
		case t == "--file":
			i++
			file = operandAt(a, i)
		case strings.HasPrefix(t, "--file="):
			file = o.tail(7)
		case t == "--extract" || t == "--get":
			extracts = true
		case tarWriteSet.has(t):
			creates = true
		case strings.HasPrefix(t, "--"):
		case astDash.MatchString(t):
			letters := []rune(t[1:])
			k := slices.IndexFunc(letters, valued)
			switch {
			case k < 0:
				flags(letters)
			case k < len(letters)-1:
				flags(letters[:k])
				take(letters[k], o.tail(k+2))
			default:
				flags(letters[:k])
				i++
				take(letters[k], operandAt(a, i))
			}
		case i == 0 && astTarFlags.MatchString(t):
			letters := []rune(t)
			flags(letters)
			for _, c := range letters {
				if valued(c) {
					i++
					take(c, operandAt(a, i))
				}
			}
		}
	}
	var out []astRecord
	if creates && file != nil && file.text() != "-" {
		out = e.target(file, follow, st)
	}
	if !extracts {
		return out
	}
	if dirs == nil {
		dirs = []*operand{makeOperand(".", false)}
	}
	var last *operand
	for _, d := range dirs {
		if d.plain() && !isAbs(d.value) && last != nil && last.plain() {
			raw := last.raw + "/" + d.raw
			d = makeOperand(last.value+"/"+d.value, false)
			d.raw = raw
		}
		out = append(out, e.target(d, follow, st)...)
		last = d
	}
	return out
}

func (e *astEngine) commit(a []*operand, st astState) []astRecord {
	var dirs []*operand
	var gitDir *operand
	commits := false
scan:
	for i := 0; i < len(a); i++ {
		t := a[i].text()
		switch {
		case lowerASCII(t) == "commit":
			commits = true
			break scan
		case t == "-C":
			i++
			dirs = append(dirs, operandAt(a, i))
		case t == "--git-dir":
			i++
			gitDir = operandAt(a, i)
		case strings.HasPrefix(t, "--git-dir="):
			gitDir = a[i].tail(10)
		case gitSkipSet.has(t):
			i++
		case strings.HasPrefix(t, "-"):
		default:
			return nil
		}
	}
	if !commits {
		return nil
	}
	all := join(a, written)
	if st.jail {
		return denies("chroot-git", all, "")
	}
	named := slices.Clone(dirs)
	if gitDir != nil {
		named = append(named, gitDir)
	}
	absolute := len(named) > 0
	for _, o := range named {
		if !o.plain() {
			return denies("unresolved-git-target", all, "")
		}
		absolute = absolute && isAbs(o.value)
	}
	for _, o := range dirs {
		st = e.chdir(o, st)
	}
	if gitDir != nil {
		o := *gitDir
		if o.value = astGitDir.ReplaceAllString(o.value, "$1"); o.value == "" {
			o.value = "/"
		}
		st = e.chdir(&o, st)
	}
	if st.unres {
		return denies("unresolved-cd", "git commit", "")
	}
	paths := sortedSet(st.cwds)
	if !absolute {
		paths = sortedSet(st.cwds, []string{e.cwd})
	}
	var out []astRecord
	for _, p := range paths {
		out = append(out, astRecord{kind: "cwd", fields: []string{p}})
	}
	return out
}
