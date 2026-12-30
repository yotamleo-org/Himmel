package autoapprove

import (
	"regexp"
	"slices"
	"strings"
)

var (
	safeBins = strings.Fields("cat tac head tail nl fold column less more most grep egrep fgrep rg ripgrep ag cut tr sort uniq comm join paste wc jq xxd od hexdump strings file base64 ls find tree stat du df realpath readlink basename dirname pwd cd pushd popd echo printf date seq true false test [ read : diff cmp cksum md5sum sha1sum sha256sum which type printenv")
	sortNext = []string{"temporary-directory", "random-source", "buffer-size", "key", "field-separator", "files0-from", "batch-size", "parallel", "sort"}
	gitReads = strings.Fields("status log diff show rev-parse rev-list describe blame annotate shortlog ls-files ls-tree cat-file for-each-ref symbolic-ref name-rev merge-base whatchanged grep count-objects var show-ref show-branch cherry verify-commit verify-tag version")
	gitAlone = strings.Fields("-p --paginate -P --no-pager --bare --no-replace-objects --no-lazy-fetch --no-optional-locks --no-advice --literal-pathspecs --glob-pathspecs --noglob-pathspecs --icase-pathspecs")
	ghReads  = map[string]string{"pr": "view list diff checks status", "issue": "view list status", "repo": "view list", "release": "view list", "run": "view list", "workflow": "view list", "label": "list", "auth": "status"}
	sortOpen = regexp.MustCompile(`^([0-9]*|&)[<>]+&?$`)
)

func abbrev(full, tok string) bool {
	n, _, _ := strings.Cut(strings.TrimPrefix(tok, "--"), "=")
	return n != "" && strings.HasPrefix(full, n)
}

func abbrevAny(tok string, full ...string) bool {
	return slices.ContainsFunc(full, func(f string) bool { return abbrev(f, tok) })
}

func shortHas(tok string, b byte) bool {
	return strings.HasPrefix(tok, "-") && strings.IndexByte(tok[1:], b) >= 0
}

func (c *check) safe(seg string) bool {
	r := resolve(seg)
	if r.status != statusBin || r.bin != "cd" {
		c.seenNonCd = true
	}
	if r.jira && (r.status != statusBin || r.bin != "node") {
		return false
	}
	switch r.status {
	case statusEmpty, statusSafe:
		return true
	case statusUnsafe:
		return false
	}
	if c.walksRoot(seg) {
		return false
	}
	a, bin := r.tokens, r.bin
	args := a[r.at+1:]
	for _, k := range args {
		w, ok := value(k)
		if !ok {
			if strings.Contains(k, "files0") || strings.Contains(k, "files-from") {
				return false
			}
			continue
		}
		if strings.Contains(w.value, "files0-from") || strings.Contains(w.value, "files-from") {
			return false
		}
		if (bin == "du" || bin == "wc" || bin == "sort") && len(w.value) > 2 && strings.HasPrefix(w.value, "--") && abbrev("files0-from", w.value) {
			return false
		}
	}
	switch bin {
	case "cd":
		if strings.ContainsRune(seg, '\t') {
			c.cdUnproven = true
		} else {
			c.noteCd(args)
		}
	case "pushd", "popd":
		c.cdUnproven = true
	}
	if slices.Contains(safeBins, bin) {
		return safeFlags(bin, a, args)
	}
	g := a[r.at:]
	switch bin {
	case "git":
		if gitReadOnly(g) {
			return true
		}
		if gitPushWithLease(g) {
			stop("force push with lease")
		}
		return false
	case "/usr/bin/git":
		return gitReadOnly(g)
	case "gh":
		return ghReadOnly(g)
	case "node":
		for _, k := range args {
			switch k {
			case "--no-warnings", "--no-deprecation", "--trace-warnings", "--trace-deprecation", "--enable-source-maps":
				continue
			}
			return !strings.HasPrefix(k, "-") && (k == "scripts/jira/dist/index.js" || strings.HasSuffix(k, "/scripts/jira/dist/index.js"))
		}
	}
	return false
}

func every(words []string, ok func(raw, v string) bool) bool {
	for _, k := range words {
		w, good := value(k)
		if !good || w.glob || !ok(k, w.value) {
			return false
		}
	}
	return true
}

func plainRedirect(raw, v string) bool {
	return !strings.ContainsAny(raw, "<>") || redirectWord(raw, v)
}

func safeFlags(bin string, a, args []string) bool {
	switch bin {
	case "find":
		return every(a, func(_, v string) bool {
			switch v {
			case "-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprintf", "-fprint0", "-fls":
				return false
			}
			return true
		})
	case "sort":
		return safeSort(a)
	case "xxd":
		ops := 0
		ok := every(args, func(raw, v string) bool {
			if strings.HasPrefix(v, "-") {
				return !shortHas(v, 'r')
			}
			if !redirectWord(raw, v) {
				ops++
			}
			return true
		})
		return ok && ops < 2
	case "uniq":
		ops, skip, dashed := 0, false, false
		ok := every(args, func(raw, v string) bool {
			switch {
			case skip:
				skip = false
			case dashed:
				ops++
			case redirectWord(raw, v):
			case v == "--":
				dashed = true
			case strings.HasPrefix(v, "--"):
				if !strings.Contains(v, "=") && abbrevAny(v, "skip-fields", "skip-chars", "check-chars") {
					skip = true
				}
			case len(v) > 1 && v[0] == '-':
				if strings.IndexByte("fsw", v[len(v)-1]) >= 0 {
					skip = true
				}
			default:
				ops++
			}
			return true
		})
		return ok && ops < 2
	case "rg", "ripgrep", "ag":
		valued := "gGpmW"
		if bin != "ag" {
			valued = "efgtTmABCjdEMr"
		}
		return every(a, func(raw, v string) bool {
			if !plainRedirect(raw, v) {
				return false
			}
			if strings.HasPrefix(v, "--") {
				return !abbrevAny(v, "pre-glob", "hostname-bin", "search-zip", "pager")
			}
			if len(v) > 1 && v[0] == '-' {
				for i := 1; i < len(v); i++ {
					if v[i] == 'z' {
						return false
					}
					if strings.IndexByte(valued, v[i]) >= 0 {
						break
					}
				}
			}
			return true
		})
	case "tree", "base64":
		return every(a, func(_, v string) bool {
			if strings.HasPrefix(v, "--") {
				return !abbrev("output", v)
			}
			return !shortHas(v, 'o')
		})
	case "file":
		return every(a, func(_, v string) bool {
			if strings.HasPrefix(v, "--") {
				return !abbrev("compile", v)
			}
			return !shortHas(v, 'C')
		})
	}
	return true
}

func safeSort(a []string) bool {
	dashed, skip, operand := false, false, false
	return every(a, func(raw, v string) bool {
		if strings.Contains(raw, "<<") || !plainRedirect(raw, v) {
			return false
		}
		if dashed {
			return true
		}
		wasDashed, wasSkip := dashed, skip
		pending := skip
		skip = false
		switch {
		case v == "--":
			if !pending {
				dashed = true
			}
		case len(v) > 1 && v[0] == '-' && v[1] != '-':
			if strings.Contains(v[1:], "o") {
				return false
			}
			if i := strings.IndexAny(v[1:], "kSTty"); i >= 0 && i == len(v)-2 {
				skip = true
			}
		case strings.HasPrefix(v, "--"):
			if abbrevAny(v, "output", "compress-program") {
				return false
			}
			if !strings.Contains(v, "=") && abbrevAny(v, sortNext...) {
				skip = true
			}
		}
		if operand {
			dashed, skip, operand = wasDashed, wasSkip, false
		} else if redirectWord(raw, v) {
			dashed, skip = wasDashed, wasSkip
			if sortOpen.MatchString(v) {
				operand = true
			}
		}
		return true
	})
}

func cook(g []string) (cooked []string, glob bool, first int, ok bool) {
	first = 999999
	for i, k := range g {
		w, good := value(k)
		if !good || k != "" && strings.IndexByte("*?[", k[0]) >= 0 {
			return nil, false, 0, false
		}
		if w.glob {
			if !glob {
				first = i
			}
			glob = true
			if w.value != "" && strings.IndexByte("-*?[", w.value[0]) >= 0 {
				return nil, false, 0, false
			}
		}
		cooked = append(cooked, w.value)
	}
	return cooked, glob, first, true
}

func gitVerb(g, cooked []string) (int, bool) {
	j := 1
	for j < len(g) {
		t, v := g[j], cooked[j]
		switch {
		case v == "-c", v == "--config-env", strings.HasPrefix(v, "--config-env="), v == "--exec-path", strings.HasPrefix(v, "--exec-path="):
			return 0, false
		case strings.HasPrefix(v, "-") && t != v:
			return 0, false
		}
		switch {
		case strings.HasPrefix(t, "--git-dir="), strings.HasPrefix(t, "--work-tree="), strings.HasPrefix(t, "--namespace="), slices.Contains(gitAlone, t):
			j++
		case t == "-C", t == "--git-dir", t == "--work-tree", t == "--namespace":
			j += 2
		case strings.HasPrefix(t, "-"):
			return 0, false
		default:
			return j, true
		}
	}
	return 0, false
}

func gitReadOnly(g []string) bool {
	cooked, glob, first, ok := cook(g)
	if !ok {
		return false
	}
	j, ok := gitVerb(g, cooked)
	if !ok || first <= j || !slices.Contains(gitReads, g[j]) {
		return false
	}
	if g[j] == "symbolic-ref" {
		if glob {
			return false
		}
		ops := 0
		for _, w := range cooked[j+1:] {
			switch {
			case strings.HasPrefix(w, "--"):
				if abbrev("delete", w) {
					return false
				}
			case strings.HasPrefix(w, "-"):
				if shortHas(w, 'd') {
					return false
				}
			default:
				ops++
			}
		}
		if ops >= 2 {
			return false
		}
	}
	for _, f := range cooked {
		switch {
		case f == "--text":
		case strings.HasPrefix(f, "--"):
			if abbrevAny(f, "output", "open-files-in-pager", "ext-diff", "textconv", "filters") {
				return false
			}
		case shortHas(f, 'O'):
			return false
		}
	}
	return true
}

func gitPushWithLease(g []string) bool {
	cooked, glob, _, ok := cook(g)
	if !ok || glob {
		return false
	}
	j, ok := gitVerb(g, cooked)
	if !ok || g[j] != "push" {
		return false
	}
	lease := false
	for m := j + 1; m < len(g); m++ {
		if g[m] == "--force-with-lease" || strings.HasPrefix(g[m], "--force-with-lease=") {
			lease = true
		}
		k := cooked[m]
		switch {
		case k == "--force-with-lease", strings.HasPrefix(k, "--force-with-lease="):
		case strings.HasPrefix(k, "--"):
			if abbrev("force", k) {
				return false
			}
		case shortHas(k, 'f'):
			return false
		}
		for _, main := range []string{"main", "master"} {
			switch k {
			case main, "+" + main, "origin/" + main, "+origin/" + main, "refs/heads/" + main, "+refs/heads/" + main:
				return false
			}
			if strings.HasSuffix(k, ":"+main) || strings.HasSuffix(k, ":refs/heads/"+main) || strings.HasPrefix(k, main+":") {
				return false
			}
		}
	}
	return lease
}

func ghReadOnly(g []string) bool {
	cooked, _, _, ok := cook(g)
	if !ok {
		return false
	}
	for _, k := range cooked {
		if strings.HasPrefix(k, "--") {
			if abbrev("web", k) {
				return false
			}
		} else if shortHas(k, 'w') {
			return false
		}
	}
	if len(g) < 3 || strings.HasPrefix(g[1], "-") || strings.HasPrefix(g[2], "-") {
		return false
	}
	return listed(ghReads[g[1]], g[2])
}
