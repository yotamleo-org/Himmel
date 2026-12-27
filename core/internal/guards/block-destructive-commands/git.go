package destructive

import (
	"os/exec"
	"slices"
	"strings"

	"himmel/core/internal/guards"
)

func (c *check) unresolvedGit(s string) {
	r := " " + s + " "
	if unresFilter.Match(c.loc, r) {
		deny("git filter-branch")
	}
	if unresReset.Match(c.loc, r) && unresHard.Match(c.loc, r) {
		deny("git reset --hard")
	}
	if unresClean.Match(c.loc, r) && unresCleanForce.Match(c.loc, r) {
		deny("git clean -f")
	}
	if unresPush.Match(c.loc, r) && unresPushForce.Match(c.loc, r) {
		deny("force push")
	}
	c.unresolvedGh(s)
}

func (c *check) git(ws words, j int, assigned, unresolved bool) {
	forced := false
options:
	for !unresolved && j < len(ws) {
		w := ws[j]
		if w.kind.unresolved() {
			unresolved = true
			break
		}
		switch t := w.text; {
		case slices.Contains(gitValueOptions, t):
			if t != "-c" || strings.Contains(c.cmd, "-C") {
				assigned = true
			}
			if j+1 >= len(ws) {
				return
			}
			v := ws[j+1]
			pair := t + ":" + v.text
			if v.kind.unresolved() || strings.HasSuffix(pair, ":") || strings.HasPrefix(pair, "-c:alias.") {
				unresolved = true
				break options
			}
			switch {
			case strings.HasPrefix(pair, "--config-env:alias."):
				deny("git --config-env alias")
			case slices.Contains(requireForceOn, pair):
			case strings.HasPrefix(pair, "-c:clean.requireforce"), strings.HasPrefix(pair, "--config-env:clean.requireforce"):
				forced = true
			case hasAnyPrefix(pair, remoteConfig):
				assigned = true
			}
			if !configPair.Match(c.loc, v.text) {
				assigned = true
			}
			j += 2
		case strings.HasPrefix(t, "--config-env=alias."):
			deny("git --config-env alias")
		case strings.HasPrefix(t, "--config-env=clean.requireforce"):
			assigned, forced = true, true
			j++
		case t == "--bare" || hasAnyPrefix(t, gitPlaceOptions):
			assigned = true
			j++
		case slices.Contains(gitPlainOptions, t) || hasAnyPrefix(t, gitPlainValues):
			j++
		case t == "" || t[0] == '-':
			unresolved = true
			break options
		default:
			break options
		}
	}
	if unresolved {
		c.unresolvedGit(ws.join(j))
		return
	}
	switch ws.text(j) {
	case "reset":
		gitReset(ws[j+1:])
	case "clean":
		gitClean(ws[j+1:], forced)
	case "checkout":
		if c.top {
			gitCheckout(ws[j+1:])
		}
	case "restore":
		if c.top {
			c.gitRestore(ws[j+1:])
		}
	case "filter-branch":
		deny("git filter-branch")
	case "push":
		c.gitPush(ws[j+1:], assigned)
	}
}

func hasAnyPrefix(s string, prefixes []string) bool {
	return slices.ContainsFunc(prefixes, func(p string) bool { return strings.HasPrefix(s, p) })
}

func gitReset(args words) {
	for _, w := range args {
		if w.text == "--" {
			return
		}
		if slices.Contains(hardOptions, w.text) ||
			((w.kind == expanded || w.kind == globbed) && strings.Contains(w.text, "--h")) {
			deny("git reset --hard")
		}
	}
}

func gitClean(args words, forced bool) {
	if forced {
		deny("git clean -f")
	}
	for _, w := range args {
		if w.text == "--" {
			return
		}
		if slices.Contains(forceOptions, w.text) ||
			(strings.HasPrefix(w.text, "-") && !strings.HasPrefix(w.text, "--") && strings.Contains(w.text, "f")) {
			deny("git clean -f")
		}
	}
}

func pathLike(w word) bool {
	return w.kind == globbed || strings.HasPrefix(w.text, ".") || strings.HasPrefix(w.text, "/") ||
		strings.HasSuffix(w.text, "/") || strings.ContainsAny(w.text, ":?*[")
}

func named(ref string) bool { return ref != "" && ref != "head" && ref != "@" }

func gitCheckout(args words) {
	const reason = "git checkout pathspec discard"
	source, operands := "", 0
	for j, w := range args {
		switch t := w.text; {
		case t == "--":
			if j+1 < len(args) && !named(source) {
				deny(reason)
			}
			return
		case slices.Contains(checkoutSafe, t):
			return
		case strings.HasPrefix(t, "--pathspec-from-file"):
			if !named(source) {
				deny(reason)
			}
		case strings.HasPrefix(t, "-"):
		case operands == 0:
			if pathLike(w) {
				deny(reason)
			}
			source = t
			operands++
		default:
			if !named(source) {
				deny(reason)
			}
			operands++
		}
	}
}

func (c *check) typedUpper(token string, at int) bool {
	size := len([]rune(token))
	total, upper := 0, 0
	for t := range strings.FieldsFuncSeq(c.cmd, func(r rune) bool { return r == ' ' || r == '\t' || r == '\n' }) {
		if chars := []rune(t); len(chars) == size && lower(t) == token {
			total++
			if c.loc.IsUpper(chars[at]) {
				upper++
			}
		}
	}
	return total > 0 && upper == total
}

func (c *check) gitRestore(args words) {
	staged, worktree, source := false, false, ""
loop:
	for j := 0; j < len(args); j++ {
		switch t := args[j].text; {
		case t == "--":
			break loop
		case slices.Contains(stagedOptions, t):
			staged = true
		case slices.Contains(worktreeOptions, t):
			worktree = true
		case hasAnyPrefix(t, sourceValues):
			_, source, _ = strings.Cut(t, "=")
		case slices.Contains(sourceOptions, t):
			j++
			source = args.text(j)
		case strings.HasPrefix(t, "--"):
		case len(t) > 1 && t[0] == '-':
			chars := []rune(t)
			for k := 1; k < len(chars); k++ {
				if chars[k] == 'w' {
					worktree = true
				}
				if chars[k] != 's' {
					continue
				}
				if c.typedUpper(t, k) {
					staged = true
					continue
				}
				if source = string(chars[k+1:]); source == "" {
					j++
					source = args.text(j)
				}
				break
			}
		}
	}
	if !named(source) && (!staged || worktree) {
		deny("git restore worktree discard")
	}
}

func (c *check) gitPush(args words, elsewhere bool) {
	force, lease, ended, from := false, false, false, 1
	var refs words
	for j := 0; j < len(args); j++ {
		w := args[j]
		t := w.text
		if ended {
			refs = append(refs, w)
			continue
		}
		switch {
		case t == "--":
			ended = true
		case slices.Contains(forceOptions, t):
			force = true
		case strings.HasPrefix(t, "--force-w"):
			lease = true
		case t == "--rep" || t == "--repo":
			elsewhere, from = true, 0
			j++
		case strings.HasPrefix(t, "--rep=") || strings.HasPrefix(t, "--repo="):
			elsewhere, from = true, 0
		case slices.Contains(pushValueOptions, t):
			j++
		case strings.HasPrefix(t, "--"):
		case strings.HasPrefix(t, "-"):
			short, _, _ := strings.Cut(t[1:], "o")
			force = force || strings.Contains(short, "f")
		default:
			refs = append(refs, w)
		}
		if (w.kind == expanded || w.kind == globbed) && strings.Contains(t, "force") {
			force = true
		}
	}
	for i := from; i < len(refs); i++ {
		if strings.Contains(":"+refs[i].text, ":+") || (refs[i].kind.unresolved() && strings.Contains(refs[i].text, "+")) {
			force = true
		}
	}
	if force || (lease && (elsewhere || c.cd || c.cwdUnknown || c.leaseProtected(refs))) {
		deny("force push")
	}
}

func (c *check) leaseProtected(refs words) bool {
	if len(refs) < 2 || refs[0] != (word{"origin", plainWord}) {
		return true
	}
	if c.protected == "" {
		c.protected = " main master "
		if branch := c.defaultBranch(); branch != "" {
			c.protected += branch + " "
		}
	}
	for _, w := range refs[1:] {
		if w.kind.unresolved() {
			return true
		}
		target := strings.TrimPrefix(w.text[strings.LastIndexByte(w.text, ':')+1:], "+")
		full := strings.TrimPrefix(target, "refs/heads/")
		short := strings.TrimPrefix(strings.TrimPrefix(target, "refs/"), "heads/")
		if short == "" || short == "head" || short[0] == '@' || strings.ContainsAny(short, "*$`") ||
			strings.Contains(c.protected, " "+short+" ") || strings.Contains(c.protected, " "+full+" ") {
			return true
		}
	}
	return false
}

func (c *check) defaultBranch() string {
	git, err := guards.LookPath(guards.Input{Env: c.env, Dir: c.dir}, "git")
	if err != nil {
		return ""
	}
	cmd := exec.Command(git, "symbolic-ref", "refs/remotes/origin/HEAD")
	cmd.Dir, cmd.Env = c.dir, append([]string{}, c.env...)
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return lower(strings.TrimPrefix(strings.TrimRight(string(out), "\n"), "refs/remotes/origin/"))
}
