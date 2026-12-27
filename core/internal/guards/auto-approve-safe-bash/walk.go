package autoapprove

import (
	"regexp"
	"strings"
)

var (
	slashes   = regexp.MustCompile(`/+`)
	dotEnd    = regexp.MustCompile(`/\.(/)?$`)
	backs     = regexp.MustCompile(`\\+`)
	rootForms = regexp.MustCompile(`^(//?|/[A-Za-z]/?|[A-Za-z]:[\\/]?|%USERPROFILE%[\\/]?)$`)
	cdWord    = regexp.MustCompile(`^[A-Za-z0-9._/~+-]+$`)
)

func rootAnchor(raw string) bool {
	w, ok := value(raw)
	if !ok {
		return false
	}
	u := dotEnd.ReplaceAllString(slashes.ReplaceAllString(w.value, "/"), "/")
	u = backs.ReplaceAllString(u, `\`)
	if rootForms.MatchString(u) || (w.tilde && (u == "~" || u == "~/")) {
		return true
	}
	if w.home {
		switch u {
		case "$HOME", "${HOME}", "$HOME/", "${HOME}/", "$USERPROFILE", "${USERPROFILE}", "$USERPROFILE/", "${USERPROFILE}/", `$USERPROFILE\`, `${USERPROFILE}\`:
			return true
		}
	}
	return false
}

func resolvesToRoot(path string) bool {
	if !strings.HasPrefix(path, "/") {
		return false
	}
	path, _, _ = strings.Cut(path, "\n")
	depth := 0
	for p := range strings.SplitSeq(path, "/") {
		switch p {
		case "", ".":
		case "..":
			depth = max(depth-1, 0)
		default:
			depth++
		}
	}
	return depth == 0
}

func braceRootwalk(w string) bool {
	if len(w) < 2 || w[0] != '{' || w[len(w)-1] != '}' {
		return false
	}
	inner := w[1 : len(w)-1]
	if strings.ContainsAny(inner, "{}") {
		return false
	}
	if strings.ContainsAny(inner, "*?[") {
		stop("glob in a brace word")
	}
	for p := range strings.SplitSeq(inner, ",") {
		if p == "" {
			continue
		}
		if strings.Trim(p, "/") == "" || dotEnd.ReplaceAllString(slashes.ReplaceAllString(p, "/"), "/") == "/" {
			return true
		}
	}
	return false
}

func (c *check) rootwalkFind(seg string) bool {
	r := resolve(seg)
	if r.status != statusBin {
		return false
	}
	switch base := r.bin[strings.LastIndexByte(r.bin, '/')+1:]; base {
	case "find", "find.exe":
	default:
		return false
	}
	a := r.tokens
	hasRoot, hasDepth := false, false
	for j := r.at + 1; j < len(a); {
		w, ok := value(a[j])
		if !ok {
			j++
			continue
		}
		switch w.value {
		case "-exec", "-execdir", "-ok", "-okdir":
			for j++; j < len(a); {
				e, ok := value(a[j])
				j++
				if ok && (e.value == ";" || e.value == `\;` || e.value == "+") {
					break
				}
			}
			continue
		case "-maxdepth":
			if j+1 < len(a) {
				if n, ok := value(a[j+1]); ok && n.value != "" && strings.Trim(n.value, "0123456789") == "" {
					hasDepth = true
				}
			}
		}
		j++
	}
	j := r.at + 1
	for j < len(a) {
		w, ok := value(a[j])
		if !ok {
			break
		}
		v := w.value
		if v == "-H" || v == "-L" || v == "-P" || v == "--" || strings.HasPrefix(v, "-O") {
			j++
		} else if v == "-D" {
			j += 2
		} else {
			break
		}
	}
	for ; j < len(a); j++ {
		w, ok := value(a[j])
		if !ok {
			hasRoot = hasRoot || braceRootwalk(a[j])
			continue
		}
		if strings.HasPrefix(w.value, "-") || w.value == "(" || w.value == "!" {
			break
		}
		hasRoot = rootAnchor(a[j]) || resolvesToRoot(w.value) || hasRoot
	}
	return hasRoot && !hasDepth
}

func (c *check) noteCd(args []string) {
	if !c.chainPlain || c.seenNonCd {
		c.cdUnproven = true
		return
	}
	t, n, tilde := "", 0, false
	for _, tok := range args {
		if !cdWord.MatchString(tok) || strings.Contains(strings.TrimPrefix(tok, "~"), "~") || strings.Contains("/"+tok+"/", "/../") {
			c.cdUnproven = true
			return
		}
		w, ok := value(tok)
		if !ok || strings.HasPrefix(w.value, "-") {
			c.cdUnproven = true
			return
		}
		t, n, tilde = w.value, n+1, w.tilde
	}
	if n != 1 {
		c.cdUnproven = true
		return
	}
	if t == "" {
		return
	}
	if strings.Contains(t, "..") {
		c.cdUnproven = true
		return
	}
	if t == "~" || strings.HasPrefix(t, "~/") {
		if !tilde {
			c.cdUnproven = true
			return
		}
		home := c.lookup("HOME")
		if home == "" {
			home = defaultHome
		}
		t = home + t[1:]
		if strings.Contains(t, "..") {
			stop("home folder with two dots")
		}
	} else if strings.HasPrefix(t, "~") {
		c.cdUnproven = true
		return
	}
	abs := strings.HasPrefix(t, "/")
	if !abs && strings.Trim(t, "./") == "" {
		return
	}
	if abs && (resolvesToRoot(t) || rootAnchor(t)) {
		c.cdUnproven = true
		return
	}
	if !abs && c.lookup("CDPATH") != "" {
		stop("CDPATH")
	}
	base := c.phys
	if base == "" {
		base = c.cwd
	}
	base, ok := enter("", base)
	if !ok {
		return
	}
	if real, ok := enter(base, t); ok {
		c.phys = real
		if real == "/" {
			c.cdUnproven = true
		}
	}
}

func (c *check) findWalksUnproven(r resolved) bool {
	a := r.tokens
	j, n := r.at+1, 0
	for j < len(a) {
		w, ok := value(a[j])
		if !ok {
			return true
		}
		v := w.value
		if v == "-H" || v == "-L" || v == "-P" || v == "--" || strings.HasPrefix(v, "-O") {
			j++
		} else if v == "-D" {
			j += 2
		} else {
			break
		}
	}
	for ; j < len(a); j++ {
		w, ok := value(a[j])
		if !ok {
			return true
		}
		if strings.HasPrefix(w.value, "-") || w.value == "(" || w.value == "!" {
			break
		}
		n++
		if strings.Contains("/"+w.value+"/", "/../") {
			return true
		}
		if c.cdUnproven && !strings.HasPrefix(w.value, "/") && a[j] != "~" && !strings.HasPrefix(a[j], "~/") {
			return true
		}
	}
	return c.cdUnproven && n == 0
}

type walker struct {
	base, plain, valued, recurse string
}

var walkers = map[string]walker{
	"du":      {"du", "shckmbxaSlHLPAz0", "dBtX", ""},
	"rg":      {"rg", "iSsnNuvwxcHIlLFpaoqzP0b", "efgtTmABCjdEMr", ""},
	"ripgrep": {"rg", "iSsnNuvwxcHIlLFpaoqzP0b", "efgtTmABCjdEMr", ""},
	"ag":      {"ag", "iSsnNuvwxcHlLFQaozfrABCD", "gGpmW", ""},
	"tree":    {"tree", "adlfiqNQpugshDFvrtcnCxA", "LIPoHT", ""},
	"ls":      {"ls", "aAcCdFfgGhHiklLmnoprsStuUvxX1", "", "R"},
	"grep":    {"grep", "iInvwxcLlqsHhoaEFGPzZbTUV0123456789", "efmABCdD", "rR"},
	"egrep":   {"grep", "iInvwxcLlqsHhoaEFGPzZbTUV0123456789", "efmABCdD", "rR"},
	"fgrep":   {"grep", "iInvwxcLlqsHhoaEFGPzZbTUV0123456789", "efmABCdD", "rR"},
}

var longOption = map[string]struct{ next, alone, joined string }{
	"ls":   {"", "all almost-all human-readable classify directory reverse size inode dereference group-directories-first numeric-uid-gid color", "color sort time-style format width"},
	"grep": {"", "ignore-case no-ignore-case invert-match word-regexp line-regexp count files-with-matches files-without-match line-number no-messages with-filename no-filename quiet silent only-matching text extended-regexp fixed-strings basic-regexp perl-regexp null color", "color include exclude exclude-dir max-count binary-files after-context before-context context"},
	"ag":   {"depth max-count width workers ignore ignore-dir path-to-ignore file-search-regex", "context after before hidden unrestricted ignore-case smart-case case-sensitive fixed-strings literal word-regexp invert-match count files-with-matches files-without-matches line-numbers numbers no-numbers column nocolumn color nocolor heading noheading stats follow nofollow search-binary skip-vcs-ignores all-text null silent vimgrep debug", "depth max-count width workers ignore ignore-dir path-to-ignore file-search-regex context after before"},
	"rg":   {"glob iglob type type-not max-depth max-count after-context before-context context threads replace max-filesize depth", "hidden no-ignore no-ignore-vcs ignore-case smart-case case-sensitive line-number no-line-number count files-with-matches files-without-match fixed-strings word-regexp invert-match no-heading heading color no-messages follow text column vimgrep json stats quiet unrestricted only-matching null", "glob iglob type type-not max-depth max-count after-context before-context context threads replace max-filesize depth color"},
	"tree": {"charset filelimit timefmt sort", "dirsfirst noreport prune du inodes device gitignore matchdirs nolinks", "charset filelimit timefmt sort"},
	"du":   {"", "summarize human-readable total apparent-size one-file-system dereference si all count-links separate-dirs bytes time", "max-depth block-size exclude time"},
}

func listed(list, name string) bool {
	return name != "" && !strings.Contains(name, " ") && strings.Contains(" "+list+" ", " "+name+" ")
}

type walk struct {
	recurse, unknown, pattern bool
	skip                      bool
	kind                      byte
}

func (s *walk) apply(kind byte, v string) {
	switch kind {
	case 'd':
		switch v {
		case "recurse":
			s.recurse = true
		case "read", "skip":
		default:
			s.unknown = true
		}
	case 'D':
		if v != "read" && v != "skip" {
			s.unknown = true
		}
	case 'n':
		if v == "" || strings.Trim(v, "0123456789") != "" {
			s.unknown = true
		}
	}
}

func (s *walk) long(base, opt string) {
	switch {
	case base == "ls" && opt == "recursive",
		base == "grep" && (opt == "recursive" || opt == "dereference-recursive" || opt == "directories=recurse"):
		s.recurse = true
		return
	case base == "grep" && (opt == "directories=read" || opt == "directories=skip"):
		return
	case base == "grep" && opt == "directories":
		s.skip, s.kind = true, 'd'
		return
	case base == "rg" && (opt == "files" || opt == "type-list"):
		s.pattern = true
		return
	}
	if base == "grep" || base == "rg" {
		flag, _, joined := strings.Cut(opt, "=")
		if flag == "regexp" || flag == "file" {
			s.pattern = true
			if !joined {
				s.skip, s.kind = true, 'x'
			}
			return
		}
	}
	table := longOption[base]
	flag, _, joined := strings.Cut(opt, "=")
	switch {
	case joined && listed(table.joined, flag):
	case !joined && listed(table.next, opt):
		s.skip, s.kind = true, 'x'
	case !joined && listed(table.alone, opt):
	default:
		s.unknown = true
	}
}

func (c *check) walksRoot(seg string) bool {
	r := resolve(seg)
	if r.status != statusBin {
		return false
	}
	base := r.bin[strings.LastIndexByte(r.bin, '/')+1:]
	if base == "find" || base == "find.exe" {
		return c.findWalksUnproven(r)
	}
	w, ok := walkers[base]
	if !ok {
		return false
	}
	s := &walk{recurse: w.base != "ls" && w.base != "grep"}
	var ops, raws []string
	operand := func(raw, tok string) {
		if !redirectWord(raw, tok) {
			ops, raws = append(ops, tok), append(raws, raw)
		}
	}
	dashed := false
	for _, raw := range r.tokens[r.at+1:] {
		v, ok := value(raw)
		if !ok {
			s.unknown = true
			continue
		}
		tok := v.value
		switch {
		case s.skip:
			s.skip = false
			s.apply(s.kind, tok)
		case dashed:
			operand(raw, tok)
		case tok == "--":
			dashed = true
		case strings.HasPrefix(tok, "--"):
			s.long(w.base, tok[2:])
		case strings.HasPrefix(tok, "-"):
			opt := tok[1:]
			for k := 0; k < len(opt); {
				f := opt[k]
				k++
				if strings.IndexByte(w.recurse, f) >= 0 {
					s.recurse = true
					continue
				}
				if strings.IndexByte(w.plain, f) >= 0 {
					continue
				}
				if strings.IndexByte(w.valued, f) < 0 {
					s.unknown = true
					break
				}
				kind := byte('x')
				switch {
				case (w.base == "grep" || w.base == "rg") && (f == 'e' || f == 'f'), base == "ag" && f == 'g':
					s.pattern = true
				case w.base == "grep" && (f == 'd' || f == 'D'):
					kind = f
				case w.base == "grep" && (f == 'm' || f == 'A' || f == 'B' || f == 'C'):
					kind = 'n'
				}
				if rest := opt[k:]; rest != "" {
					s.apply(kind, rest)
				} else {
					s.skip, s.kind = true, kind
				}
				break
			}
		default:
			operand(raw, tok)
		}
	}
	if (w.base == "grep" || w.base == "rg" || w.base == "ag") && !s.pattern && len(ops) > 0 {
		ops, raws = ops[1:], raws[1:]
	}
	if s.unknown {
		return true
	}
	if !s.recurse {
		return false
	}
	if c.cdUnproven && len(ops) == 0 {
		return true
	}
	for j, tok := range ops {
		raw := raws[j]
		if strings.ContainsAny(raw, "*?[{") || strings.Contains(tok, "..") {
			return true
		}
		if raw == "~" || strings.HasPrefix(raw, "~/") {
			continue
		}
		if strings.HasPrefix(tok, "~") || strings.HasPrefix(tok, "$") || strings.HasPrefix(tok, "%") {
			return true
		}
		if c.cdUnproven && !strings.HasPrefix(tok, "/") {
			return true
		}
		if resolvesToRoot(tok) || rootAnchor(tok) {
			return true
		}
	}
	return false
}
