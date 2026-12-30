package blockeditlivesettings

import (
	"os"
	"os/user"
	"slices"
	"strconv"
	"strings"

	"himmel/core/internal/shell"
)

func isSensitive(name string) bool { return anyStar(name, sensitiveNames...) }

func (g *guard) exported(name string) bool {
	_, ok := shell.Lookup(g.input.Env, name)
	return ok || name == "PWD" || name == "SHLVL"
}

func (g *guard) setsHarmless(word string) bool {
	name := before(word, "=")
	return g.match(nameRE, name) && !isSensitive(name) && !g.exported(name)
}

func (g *guard) substitutes() bool {
	for _, sep := range g.seps {
		if oneOf(sep, "$(", "`", "<(", ">(") {
			return true
		}
	}
	return false
}

func (g *guard) plainSeparators() bool {
	for _, sep := range g.seps {
		if !oneOf(sep, ";", "&&", "||", "|", "nl", "") {
			return false
		}
	}
	return !g.substitutes()
}

func (w word) plain() bool { return !w.Expands && !w.Globs }

func fromRoot(w string) bool { return strings.HasPrefix(w, "/") || strings.HasPrefix(w, "~/") }

func isPython(name string) bool {
	return name == "python" || strings.HasPrefix(name, "python") && isDigit(name[6:min(7, len(name))])
}

func (g *guard) shortOption(w, letter string) bool {
	if !strings.HasPrefix(w, "-") {
		return false
	}
	c := g.ch(w, 1)
	return c != "" && c != "-" && strings.Contains(w[1+len(c):], letter)
}

type grepOptions struct{ value, done bool }

func (o *grepOptions) reads(w string) bool {
	if o.value {
		o.value = false
		return true
	}
	if o.done {
		return true
	}
	switch {
	case w == "--":
		o.done = true
	case oneOf(w, "-e", "-f", "--regexp", "--file"):
		o.value = true
	case strings.HasPrefix(w, "--op"):
		return false
	case strings.HasPrefix(w, "--"):
	case len(w) > 1 && w[0] == '-':
		for i := 1; i < len(w); i++ {
			switch w[i] {
			case 'O':
				return false
			case 'e', 'f':
				o.value = i == len(w)-1
				return true
			}
		}
	}
	return true
}

type subcommand string

func (s *subcommand) next(w, low string) {
	switch {
	case *s == "" && w == "-C":
		*s = "C"
	case *s == "C":
		*s = ""
	case *s == "":
		*s = subcommand("x" + low)
	}
}

type reading struct {
	at      int
	first   string
	sub     subcommand
	grep    grepOptions
	files   int
	value   bool
	done    bool
	program int
	copies  []string
	code    int
}

func (g *guard) onlyReads() bool {
	if !g.plainSeparators() {
		return false
	}
	segment, r := -1, reading{at: -1}
	for k, w := range g.w {
		if w.Segment != segment {
			if segment >= 0 && !g.endReading(&r) {
				return false
			}
			segment, r = w.Segment, reading{at: -1}
		}
		if w.low == "tee" || strings.HasSuffix(w.low, "/tee") {
			return false
		}
		if op := w.Redirect; op != "" {
			switch {
			case strings.Contains(op, "<>"):
				return false
			case strings.HasSuffix(op, ">&"):
				if !isDigit(w.Text) && w.Text != "-" || w.Expands {
					return false
				}
			case strings.Contains(op, ">"):
				if w.Text != "/dev/null" {
					return false
				}
			}
			continue
		}
		if r.at < 0 {
			if w.Assignment {
				if !g.setsHarmless(w.Text) {
					return false
				}
				r.first = "assign"
				continue
			}
			if r.first == "assign" || !w.plain() {
				return false
			}
			r.first, r.at = w.low, k
			continue
		}
		if !g.wordReads(&r, w) {
			return false
		}
	}
	return segment < 0 || g.endReading(&r)
}

func (g *guard) wordReads(r *reading, w word) bool {
	switch r.first {
	case "rg":
		if w.Expands || w.Globs && !fromRoot(w.Text) {
			return false
		}
	case "less", "git", "sed", "eval", "sort", "printf", "uniq":
		if !w.plain() {
			return false
		}
	}
	ok := true
	switch {
	case r.first == "uniq":
		r.uniq(w.Text)
	case r.first == "awk":
		ok = r.awk(w)
	case r.first == "cp":
		ok = r.copy(w)
	case isPython(r.first):
		ok = g.pythonWord(r, w)
	}
	if !ok {
		return false
	}
	if r.first == "git" {
		r.sub.next(w.Text, w.low)
		if r.sub == "xgrep" && !r.grep.reads(w.Text) {
			return false
		}
	}
	low := w.low
	starts := func(list ...string) bool {
		for _, p := range list {
			if strings.HasPrefix(low, p) {
				return true
			}
		}
		return false
	}
	switch r.first {
	case "less":
		return !starts("-o", "--log-file", "+") && !g.shortOption(low, "o")
	case "jq":
		return !starts("-i", "--in-place")
	case "sort":
		return !starts("-o", "--o", "--co") && !g.shortOption(low, "o")
	case "printf":
		return !starts("-v") && !g.match(printfNRE, low)
	case "git":
		return !starts("--output")
	case "rg":
		return !starts("--pre")
	}
	return true
}

func (g *guard) endReading(r *reading) bool {
	if r.at < 0 {
		return true
	}
	switch r.first {
	case "cat", "head", "tail", "grep", "diff", "wc", "jq", "rg", "less", "cut", "sort", "tr", "echo", "printf", "ls", "eval":
		return true
	case "sed":
		return g.sedReads(r.at, false)
	case "git":
		return oneOf(string(r.sub), "xdiff", "xshow", "xlog", "xstatus", "xblame", "xgrep")
	case "tar", "unzip":
		return g.listsArchive(r.at, r.first)
	case "uniq":
		return r.files <= 1
	case "awk":
		return r.program == 2
	case "cp":
		return g.copiesToScratch(r.copies)
	}
	return isPython(r.first) && r.code == 2
}

func (r *reading) uniq(w string) {
	switch {
	case r.value:
		r.value = false
	case r.done:
		r.files++
	case w == "--":
		r.done = true
	case oneOf(w, "-f", "-s", "-w", "--skip-fields", "--skip-chars", "--check-chars"):
		r.value = true
	case len(w) > 1 && w[0] == '-':
	default:
		r.files++
	}
}

func (r *reading) awk(w word) bool {
	option := len(w.Text) > 1 && w.Text[0] == '-'
	if r.program == 2 {
		return !option && !w.Expands && (!w.Globs || fromRoot(w.Text))
	}
	if !w.plain() {
		return false
	}
	if r.program == 1 {
		r.program = 0
		return true
	}
	switch {
	case w.Text == "-F" || w.Text == "-v":
		r.program = 1
		return true
	case strings.HasPrefix(w.Text, "-F") || strings.HasPrefix(w.Text, "-v"):
		return true
	case strings.HasPrefix(w.Text, "-"):
		return false
	}
	if anyOf(w.low, ">|@") || strings.Contains(w.low, "system") || strings.Contains(w.low, "getline") {
		return false
	}
	r.program = 2
	return true
}

func (r *reading) copy(w word) bool {
	if !w.plain() {
		return false
	}
	if !r.done {
		if w.Text == "--" {
			r.done = true
			return true
		}
		if len(w.Text) > 1 && w.Text[0] == '-' {
			return strings.Trim(w.Text[1:], "fpaRrvnu") == ""
		}
	}
	r.copies = append(r.copies, w.Text)
	return true
}

func (g *guard) pythonWord(r *reading, w word) bool {
	switch r.code {
	case 0:
		if w.Text == "-c" {
			r.code = 1
			return true
		}
		return len(w.Text) > 1 && w.Text[0] == '-' && strings.Trim(w.Text[1:], "IBuEsSOq") == ""
	case 1:
		if !w.plain() || !g.pythonBodyReads(w.Text, false, "") {
			return false
		}
		r.code = 2
		return true
	}
	return false
}

func (g *guard) scratchFolder() (written, real string, ok bool) {
	u, err := user.LookupId(strconv.Itoa(os.Geteuid()))
	if err != nil || !strings.HasPrefix(u.HomeDir, "/") {
		return "", "", false
	}
	written = strings.TrimSuffix(u.HomeDir, "/") + "/himmel_tmp"
	real, ok = g.canon(written)
	return written, real, ok && real != ""
}

func isRunFolder(path, scratch string) bool {
	for _, kind := range []string{"/run.", "/session."} {
		if rest, ok := strings.CutPrefix(path, scratch+kind); ok && rest != "" && rest[0] != '/' {
			return true
		}
	}
	return false
}

func (g *guard) scratchWritten(path string) bool {
	written, _, ok := g.scratchFolder()
	return ok && isRunFolder(path, written)
}

func (g *guard) scratchReal(path string) bool {
	_, real, ok := g.scratchFolder()
	return ok && isRunFolder(path, real)
}

func (g *guard) isFenced(path string) bool {
	f := g.fencePaths()
	return g.isOn(f.t3Files, path) || g.isOn(f.t3Dirs, path) || g.isUnder(f.registry, path) || g.isUnder(f.agy, path) || g.isUnder(f.harnesses, path)
}

func (g *guard) copiesToScratch(list []string) bool {
	if len(list) < 2 || g.variantDest {
		return false
	}
	to := list[len(list)-1]
	if !anyStar(to, "/tmp/*", "/var/tmp/*") && !g.scratchWritten(to) || strings.Contains(to, "..") || hasClaude(to) {
		return false
	}
	real, ok := g.canon(to)
	if !ok || !inTemp(real) && !g.scratchReal(real) {
		return false
	}
	low := g.lower(strings.TrimSuffix(real, "/"))
	if strings.Contains(low, ".claude") || low == g.repo.primaryRoot || low == g.repo.ownRoot || low == g.repo.homeRootDir || g.isFenced(real) {
		return false
	}
	if !g.isDir(real) {
		return true
	}
	for _, from := range list[:len(list)-1] {
		leaf := base(strings.TrimSuffix(from, "/"))
		if oneOf(leaf, "", ".", "..") {
			return false
		}
		file, ok := g.canon(real + "/" + leaf)
		low := g.lower(file)
		if !ok || !inTemp(low) && !g.scratchReal(file) || strings.Contains(low, ".claude") || g.isFenced(low) {
			return false
		}
	}
	return true
}

func (g *guard) listsArchive(at int, program string) bool {
	n := 0
	for j := at + 1; j < len(g.w) && g.w[j].Segment == g.w[at].Segment; j++ {
		w := g.w[j]
		if w.Redirect != "" {
			continue
		}
		option := len(w.Text) > 1 && w.Text[0] == '-'
		switch {
		case n == 0 && program == "unzip":
			if w.Text != "-l" {
				return false
			}
		case n == 0:
			mode := strings.TrimPrefix(w.Text, "-")
			if strings.Trim(mode, "tvzjJf") != "" || strings.Index(mode, "f") != len(mode)-1 || !strings.Contains(w.Text, "t") {
				return false
			}
		default:
			if w.Globs || option || program == "tar" && n == 1 && strings.Contains(w.Text, ":") {
				return false
			}
			if w.Expands && !g.knownValue(w.Text, j) {
				return false
			}
		}
		n++
	}
	return n >= 2
}

func (g *guard) knownValue(text string, k int) bool {
	literal := ""
	for {
		head, rest, ok := strings.Cut(text, "$")
		literal += head
		if !ok {
			break
		}
		var name string
		if strings.HasPrefix(rest, "{") {
			name, text, ok = strings.Cut(rest[1:], "}")
			if !ok || !g.match(nameRE, name) {
				return false
			}
		} else {
			m := g.find(namePrefixRE, rest)
			if m == nil {
				return false
			}
			name, text = m[0], rest[len(m[0]):]
		}
		if !g.knownName(name, k) {
			return false
		}
	}
	return len(literal) < 2 || literal[0] != '-'
}

func (g *guard) knownName(name string, k int) bool {
	if g.exported(name) {
		return false
	}
	sure := false
	for i, w := range g.w {
		if !w.Assignment || before(w.Text, "=") != name {
			continue
		}
		if i >= k || !w.plain() {
			return false
		}
		value := after(w.Text, "=")
		if strings.HasPrefix(value, "-") || g.loc.HasSpace(value) || anyOf(value, "*?:[") {
			return false
		}
		runs := !oneOf(g.seps[w.Segment], "|", "|&", "&")
		for _, sep := range g.seps[:w.Segment] {
			runs = runs && oneOf(sep, ";", "nl")
		}
		for _, other := range g.w {
			if other.Segment == w.Segment && other.Redirect == "" && !other.Assignment {
				runs = false
			}
		}
		sure = sure || runs
	}
	return sure
}

func (g *guard) runsNoShell() bool {
	if !g.plainSeparators() {
		return false
	}
	type state struct {
		at      int
		first   string
		sub     subcommand
		grep    grepOptions
		assigns bool
		rtk     int
	}
	fresh := state{at: -1}
	segment, r := -1, fresh
	end := func() bool {
		if r.at < 0 {
			return true
		}
		switch r.first {
		case "cat", "head", "tail", "grep", "egrep", "fgrep", "cut", "wc", "tr", "uniq", "sort", "echo", "printf", "ls", "true", "false", "jq",
			"diff", "cmp", "comm", "basename", "dirname", "realpath", "readlink", "pwd", "stat", "cd", "pushd", "popd", "mkdir":
			return true
		case "sed":
			return g.sedReads(r.at, true)
		case "git":
			return oneOf(string(r.sub), "xdiff", "xshow", "xlog", "xstatus", "xblame", "xgrep", "xrev-parse", "xls-files", "xcommit", "xadd",
				"xbranch", "xmerge-base", "xcat-file", "xls-tree", "xdescribe", "xshortlog")
		case "gh":
			return oneOf(string(r.sub), "gapi", "gpr", "gissue", "grun", "grelease", "gsearch")
		}
		return false
	}
	for k, w := range g.w {
		if w.Segment != segment {
			if segment >= 0 && !end() {
				return false
			}
			segment, r = w.Segment, fresh
		}
		switch {
		case w.Redirect != "":
		case r.at < 0 && w.Assignment:
			if !g.setsHarmless(w.Text) {
				return false
			}
			r.assigns = true
		case r.at < 0:
			if r.assigns || !w.plain() {
				return false
			}
			r.first, r.at = w.low, k
		default:
			if r.first == "rtk" && r.rtk == 0 {
				if w.low == "proxy" {
					r.rtk, r.first, r.at = 1, "", -1
					continue
				}
				if !oneOf(w.low, "-v", "-vv", "-vvv", "--skip-env") {
					r.rtk = 2
				}
			}
			if r.first == "sort" && strings.HasPrefix(w.low, "--co") ||
				r.first == "printf" && (strings.HasPrefix(w.low, "-v") || g.match(printfNRE, w.low)) {
				return false
			}
			if r.first == "git" {
				r.sub.next(w.Text, w.low)
				if r.sub == "xgrep" && !r.grep.reads(w.Text) {
					return false
				}
			} else if r.first == "gh" && r.sub == "" {
				r.sub = subcommand("g" + w.low)
			}
		}
	}
	return segment < 0 || end()
}

/** ansiEndsPatterns: every $' of the command is the end of a search pattern, and only searches and plain readers run beside it. */
func (g *guard) ansiEndsPatterns() bool {
	const mark, opener = "\x02", "$'"
	if strings.Contains(g.cmd, mark) {
		return false
	}
	st, ok := shell.Tokenize(strings.ReplaceAll(g.cmd, opener, mark+"'"))
	if !ok || st.ANSIC || st.Heredoc || slices.ContainsFunc(st.Separators, func(s string) bool { return !oneOf(s, ";", "&&", "||", "|", "nl", "") }) {
		return false
	}
	have, segment, pattern := 0, -1, false
	state, next, piped := "", "", "0"
	for _, w := range st.Words {
		if w.Segment != segment {
			piped = "0"
			for s := max(segment, 0); s < w.Segment; s++ {
				if st.Separators[s] == "|" {
					piped = "1"
				}
			}
			segment, state, next, pattern = w.Segment, "start", "", false
		}
		hit := false
		if w.Redirect != "" {
			if !inputOrNowhere(w.Redirect + ":" + w.Text) {
				return false
			}
			continue
		}
		switch state {
		case "start":
			key := piped + ":" + w.Text
			switch {
			case strings.HasSuffix(key, ":grep") || strings.HasSuffix(key, ":egrep") || strings.HasSuffix(key, ":fgrep") || strings.HasSuffix(key, ":rg"):
				state = "args"
			case strings.HasSuffix(key, ":nice"):
				state = "nice"
			case key == "0:git":
				state = "git"
			case piped == "0" || oneOf(key, "1:head", "1:tail", "1:wc", "1:cat"):
				state = "no"
			default:
				return false
			}
		case "nice":
			switch {
			case w.Text == "-n":
				state = "niceval"
			case piped == "0":
				state = "no"
			default:
				return false
			}
		case "niceval":
			state = "start"
		case "git":
			state = "no"
			if w.Text == "grep" {
				state = "args"
			}
		case "args":
			a := w.Text
			short := len(a) > 1 && a[0] == '-' && a[1] != '-'
			switch {
			case next == "pat":
				hit, next = true, ""
			case next == "val":
				next = ""
			case strings.HasPrefix(a, "--pre") || strings.HasPrefix(a, "--hostname-bin") || strings.HasPrefix(a, "--op") || short && strings.Contains(a[1:], "O"):
				return false
			case a == "-e" || a == "--regexp" || short && len(a) > 2 && strings.HasSuffix(a, "e"):
				next, pattern = "pat", true
			case strings.HasPrefix(a, "--regexp="):
				hit, pattern = true, true
			case a == "-f":
				next, pattern = "val", true
			case oneOf(a, "-m", "-A", "-B", "-C", "-g", "-t", "--glob", "--iglob", "--type"):
				next = "val"
			case strings.HasPrefix(a, "-"):
			case !pattern:
				hit, pattern = true, true
			}
		}
		if hit && !w.Expands {
			if rest, ok := strings.CutSuffix(w.Text, mark); ok && !strings.Contains(rest, mark) {
				have++
			}
		}
	}
	n := strings.Count(g.cmd, opener)
	return n > 0 && have == n
}

func inputOrNowhere(r string) bool {
	return strings.HasPrefix(r, "<:") || strings.HasPrefix(r, "<<<:") || len(r) > 1 && isDigit(r[:1]) && strings.HasPrefix(r[1:], "<:") ||
		strings.HasSuffix(r, ":/dev/null") || strings.HasSuffix(r, ">&:1") || strings.HasSuffix(r, ">&:2")
}

func (g *guard) sedReads(at int, inPlace bool) bool {
	scripts, operands := 0, false
	script := func(w word, text string) bool {
		scripts++
		return w.plain() && g.sedInert(text)
	}
	inside := func(j int) bool { return j < len(g.w) && g.w[j].Segment == g.w[at].Segment }
	for j := at + 1; inside(j); j++ {
		w := g.w[j]
		if w.Redirect != "" {
			continue
		}
		a := w.Text
		if operands {
			if scripts == 0 && !script(w, a) {
				return false
			}
			continue
		}
		switch {
		case a == "-e" || a == "--expression":
			if j++; !inside(j) || !script(g.w[j], g.w[j].Text) {
				return false
			}
		case strings.HasPrefix(a, "--expression="):
			if !script(w, strings.TrimPrefix(a, "--expression=")) {
				return false
			}
		case len(a) > 2 && strings.HasPrefix(a, "-e"):
			if !script(w, a[2:]) {
				return false
			}
		case strings.HasPrefix(a, "-f") || a == "--file" || strings.HasPrefix(a, "--file="):
			return false
		case strings.HasPrefix(a, "-i") || a == "--in-place" || strings.HasPrefix(a, "--in-place="):
			if !inPlace {
				return false
			}
		case a == "-l" || a == "--line-length":
			j++
		case strings.HasPrefix(a, "--line-length=") || len(a) > 2 && strings.HasPrefix(a, "-l") && isDigit(a[2:3]):
		case a == "--":
			operands = true
		case oneOf(a, "--posix", "--debug", "--sandbox", "--quiet", "--silent", "--regexp-extended", "--separate", "--unbuffered", "--null-data", "--zero-terminated", "--follow-symlinks"):
		case strings.HasPrefix(a, "-") && strings.Trim(a[1:], "nErsuz") != "":
			return false
		case len(a) > 1 && a[0] == '-':
		default:
			if scripts == 0 && !script(w, a) {
				return false
			}
		}
	}
	return scripts > 0
}

func (g *guard) sedInert(s string) bool {
	defer g.plain()()
	if strings.Contains(s, "\n") {
		return false
	}
	if m := g.find(sedAddressRE, s); m != nil {
		s = s[len(m[0]):]
	}
	if s == "p" || s == "d" {
		return true
	}
	if len(s) < 2 || s[0] != 's' || s[1] == '\\' || s[1] == ' ' {
		return false
	}
	parts, i := 0, 2
	for i < len(s) && parts < 2 {
		if s[i] == '\\' {
			i += 2
			continue
		}
		if s[i] == s[1] {
			parts++
		}
		i++
	}
	return parts == 2 && strings.Trim(s[i:], "gpiImM0123456789") == ""
}
