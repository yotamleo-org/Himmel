package maincheckout

import (
	"slices"
	"strings"

	"himmel/core/internal/shell"
)

func skipOptions(a []*operand, valued ...string) int {
	i := 0
	for i < len(a) {
		t := a[i].text()
		switch {
		case t == "--":
			return i + 1
		case !strings.HasPrefix(t, "-") || t == "-":
			return i
		case oneOf(t, valued...):
			i++
		}
		i++
	}
	return i
}

func anyText(t []string, pick func(string) bool) bool { return slices.ContainsFunc(t, pick) }

func (e *astEngine) call(a []*operand, redirs []shell.Redirect, st astState) ([]astRecord, astState) {
	if len(a) == 0 {
		return nil, st
	}
	first, rest := a[0], a[1:]
	if first.amb {
		return denies(first.reason, first.raw, first.why), st
	}
	if !first.lit {
		return nil, st
	}
	name, ok := lastPart(first.value)
	if !ok {
		panic(astFault{})
	}
	name = strings.TrimSuffix(lowerASCII(name), ".exe")
	t := texts(rest)
	behind := func(i int) ([]astRecord, astState) { return e.call(operandsFrom(rest, i), redirs, st) }
	has := func(names ...string) bool {
		return anyText(t, func(x string) bool { return oneOf(x, names...) })
	}

	switch name {
	case "cd", "pushd":
		return e.cd(name, rest, t, redirs, st)
	case "popd":
		if len(rest) == 0 && len(st.stack) > 0 {
			last := len(st.stack) - 1
			st.cwds, st.unres, st.stack = st.stack[last].cwds, st.stack[last].unres, st.stack[:last]
			return nil, st
		}
		return nil, lost(st)
	case "command":
		i := skipOptions(rest)
		if anyText(t[:min(i, len(t))], astShows.MatchString) {
			return nil, st
		}
		return behind(i)
	case "builtin", "nohup", "--":
		return behind(0)
	case "exec":
		return behind(skipOptions(rest, "-a"))
	case "time":
		return behind(skipOptions(rest, "-f", "-o", "--format", "--output"))
	case "setsid":
		return behind(skipOptions(rest))
	case "nice":
		return behind(skipOptions(rest, "-n", "--adjustment"))
	case "timeout":
		return behind(skipOptions(rest, "-s", "-k", "--signal", "--kill-after") + 1)
	case "stdbuf":
		return behind(skipOptions(rest, "-i", "-o", "-e", "--input", "--output", "--error"))
	case "ionice":
		if has("-p", "-P", "-u") {
			return nil, st
		}
		return behind(skipOptions(rest, "-c", "-n", "--class", "--classdata"))
	case "chrt":
		if has("-p", "--pid") {
			return nil, st
		}
		return behind(skipOptions(rest, "-T", "-P", "-D") + 1)
	case "taskset":
		if anyText(t, astTaskPid.MatchString) {
			return nil, st
		}
		return behind(skipOptions(rest) + 1)
	case "doas":
		return behind(skipOptions(rest, "-u", "-C"))
	case "xargs":
		return behind(skipOptions(rest, xargsValues...))
	case "env":
		return e.env(rest, redirs, st)
	case "sudo":
		return e.sudo(rest, redirs, st)
	case "chroot":
		i := skipOptions(rest, "--userspec", "--groups")
		if i >= len(rest) {
			return nil, st
		}
		return e.rooted(rest[i], rest[i+1:], redirs, st)
	case "eval":
		if len(rest) == 0 {
			return nil, st
		}
		out := bodyOf(rest, st)
		if slices.ContainsFunc(rest, func(o *operand) bool { return astMoves.MatchString(o.shown()) }) {
			st.unres = true
		}
		return out, st
	case "su", "runuser", "script", "flock":
		for i, x := range t {
			var b *operand
			switch {
			case astCommand.MatchString(x), x == "--command":
				b = operandAt(rest, i+1)
			case strings.HasPrefix(x, "--command="):
				b = rest[i].tail(10)
			default:
				continue
			}
			if b != nil {
				return bodyOf([]*operand{b}, st), st
			}
			break
		}
		if name == "flock" {
			return behind(skipOptions(rest, "-E", "-w", "--conflict-exit-code", "--timeout") + 1)
		}
	case "sed":
		return e.sed(rest, st), st
	case "tee":
		return e.tee(rest, st), st
	case "rm", "touch", "truncate":
		return e.remove(name, rest, st), st
	case "cp", "mv":
		return e.copy(name, rest, st), st
	case "ln":
		return e.link(rest, st), st
	case "install":
		return e.install(rest, st), st
	case "rsync":
		return e.rsync(rest, st), st
	case "dd":
		return e.dd(rest, st), st
	case "tar", "gtar", "bsdtar":
		return e.tar(rest, st), st
	case "git":
		return e.commit(rest, st), st
	case "grep", "egrep", "fgrep", "ugrep", "ug":
		if anyText(t, astGrepWrite.MatchString) {
			return denies("ast-unresolved", first.raw, "ugrep --filter or --save-config"), st
		}
	default:
		if oneOf(name, shellSet...) {
			return e.shell(first, rest, redirs, st), st
		}
	}
	return nil, st
}

func (e *astEngine) cd(name string, rest []*operand, t []string, redirs []shell.Redirect, st astState) ([]astRecord, astState) {
	i := 0
	for i < len(t) && astCdOption.MatchString(t[i]) {
		i++
	}
	if i < len(t) && t[i] == "--" {
		i++
	}
	physical := anyText(t[:i], astCdPhysical.MatchString)
	o := operandAt(rest, i)
	if o == nil {
		if name == "cd" {
			return e.cdTo(e.homeOperand(), st, false, false, redirs)
		}
		st.unres = st.unres || len(st.stack) > 0
		return nil, st
	}
	if name == "pushd" {
		st.stack = append(slices.Clone(st.stack), astFolder{st.cwds, st.unres})
	}
	if v := o.text(); v == "-" || astCdStack.MatchString(v) {
		return nil, lost(st)
	}
	return e.cdTo(o, st, physical, len(rest) > i+1, redirs)
}

func (e *astEngine) jailed(ro *operand, more []*operand, redirs []shell.Redirect, st astState) []astRecord {
	const kind = "unresolved-chroot"
	switch {
	case st.jail:
		return denies(kind, ro.raw, "a chroot inside a chroot")
	case !ro.plain() || ro.value == "":
		return denies(kind, ro.raw, "")
	}
	roots := e.absolute(ro.value, st)
	if len(roots) != 1 {
		return denies(kind, ro.raw, "")
	}
	out := []astRecord{{kind: "root", fields: []string{roots[0]}}}
	inner, _ := e.call(more, redirs, astState{cwds: []string{"/"}, jail: true})
	return append(append(out, inner...), astRecord{kind: "root", fields: []string{""}})
}

func onlySlashes(v string) bool {
	v = strings.TrimSuffix(v, "\n")
	return v != "" && strings.Trim(v, "/") == ""
}

func optionWord(a []*operand, i int, flags, value string) (*operand, int) {
	if value == "" {
		return operandAt(a, i+1), i + 2
	}
	return a[i].tail(2 + len(flags)), i + 1
}

func (e *astEngine) env(rest []*operand, redirs []shell.Redirect, st astState) ([]astRecord, astState) {
	var dir, split *operand
	ended := false
	i := 0
scan:
	for i < len(rest) {
		o := rest[i]
		x := o.text()
		switch {
		case x == "--":
			ended = true
			i++
		case !ended && x == "--chdir":
			dir = operandAt(rest, i+1)
			i += 2
		case !ended && strings.HasPrefix(x, "--chdir="):
			dir = o.tail(8)
			i++
		case !ended && x == "--split-string":
			split = operandAt(rest, i+1)
			i += 2
			break scan
		case !ended && strings.HasPrefix(x, "--split-string="):
			split = o.tail(15)
			i++
			break scan
		case !ended && (x == "--unset" || x == "--argv0"):
			i += 2
		case !ended && (strings.HasPrefix(x, "--") || x == "-"):
			i++
		case !ended && strings.HasPrefix(x, "-"):
			if !astEnvOption.MatchString(x) {
				return denies("ast-unresolved", o.raw, "an env option this model does not know"), st
			}
			m := astEnvParts.FindStringSubmatch(x)
			if m[2] == "" {
				i++
				continue
			}
			var v *operand
			v, i = optionWord(rest, i, m[1], m[3])
			switch m[2] {
			case "C":
				dir = v
			case "S":
				split = v
				break scan
			}
		case astAssign.MatchString(x), !o.lit && !o.amb && astAssign.MatchString(o.prefix):
			i++
		default:
			break scan
		}
	}
	inner := st
	if dir != nil {
		inner = e.chdir(dir, st)
	}
	if split != nil {
		return bodyOf(append([]*operand{split}, operandsFrom(rest, i)...), inner), st
	}
	out, _ := e.call(operandsFrom(rest, i), redirs, inner)
	return out, st
}

func (e *astEngine) sudo(rest []*operand, redirs []shell.Redirect, st astState) ([]astRecord, astState) {
	var dir, root *operand
	login := false
	i := 0
scan:
	for i < len(rest) {
		o := rest[i]
		x := o.text()
		switch {
		case x == "--":
			i++
			break scan
		case x == "--chdir":
			dir = operandAt(rest, i+1)
			i += 2
		case strings.HasPrefix(x, "--chdir="):
			dir = o.tail(8)
			i++
		case x == "--chroot":
			root = operandAt(rest, i+1)
			i += 2
		case strings.HasPrefix(x, "--chroot="):
			root = o.tail(9)
			i++
		case x == "--login":
			login = true
			i++
		case oneOf(x, sudoSkipSet...):
			i += 2
		case strings.HasPrefix(x, "--"):
			i++
		case x != "-" && astSudoOption.MatchString(x):
			m := astSudoParts.FindStringSubmatch(x)
			login = login || strings.Contains(m[1], "i")
			if m[2] == "" {
				i++
				continue
			}
			var v *operand
			v, i = optionWord(rest, i, m[1], m[3])
			switch m[2] {
			case "D":
				dir = v
			case "R":
				root = v
			}
		case x != "-" && strings.HasPrefix(x, "-"):
			return denies("ast-unresolved", o.raw, "a sudo option this model does not know"), st
		case astAssign.MatchString(x):
			i++
		default:
			break scan
		}
	}
	more := operandsFrom(rest, i)
	switch {
	case root != nil && dir != nil:
		return denies("unresolved-chroot", root.raw, "sudo -R with -D"), st
	case root != nil:
		return e.rooted(root, more, redirs, st)
	}
	inner := st
	if login {
		inner.unres = true
	} else if dir != nil {
		inner = e.chdir(dir, st)
	}
	out, _ := e.call(more, redirs, inner)
	return out, st
}

func (e *astEngine) rooted(ro *operand, more []*operand, redirs []shell.Redirect, st astState) ([]astRecord, astState) {
	if !st.jail && ro.plain() && onlySlashes(ro.value) {
		return e.call(more, redirs, st)
	}
	return e.jailed(ro, more, redirs, st), st
}

func (e *astEngine) shell(first *operand, rest []*operand, redirs []shell.Redirect, st astState) []astRecord {
	for i := 0; i < len(rest); i++ {
		x := rest[i].text()
		switch {
		case astShellBody.MatchString(x):
			if b := operandAt(rest, i+1); b != nil {
				return bodyOf([]*operand{b}, st)
			}
			return nil
		case oneOf(x, "-o", "+o", "-O", "+O"):
			i++
		case x != "--" && (strings.HasPrefix(x, "-") || strings.HasPrefix(x, "+")):
		default:
			return nil
		}
	}
	for _, r := range slices.Backward(redirs) {
		if r.FD != nil && *r.FD != "0" || !oneOf(r.Op, "<<", "<<-", "<<<") {
			continue
		}
		if r.Here != nil {
			if !r.Here.Literal {
				return denies("unresolved-heredoc", first.raw, "")
			}
			return bodyRecord(*r.Here.Text, true, st)
		}
		o := operands(r.Word)
		if len(o) != 1 {
			return denies("ast-unresolved", r.Word.Raw, "")
		}
		return bodyOf(o, st)
	}
	return nil
}
