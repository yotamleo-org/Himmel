package integrity

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"
)

const (
	varName = `[A-Za-z_][A-Za-z0-9_]*`
	jsWS    = `\t\n\v\f\r \x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}`
)

// js compiles a pattern whose \s is JavaScript's whitespace class, which is
// wider than RE2's.
func js(pattern string) *regexp.Regexp {
	return regexp.MustCompile(strings.ReplaceAll(pattern, `\s`, `[`+jsWS+`]`))
}

func jsSpace(r rune) bool {
	return strings.ContainsRune("\t\n\v\f\r \u00a0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff", r) || (r >= 0x2000 && r <= 0x200a)
}

// The JS patterns end in a lookahead, which RE2 lacks; followedByWord and
// assignValue apply it after the match.
var (
	lastRef     = regexp.MustCompile(`(?s)^.*(?:\$\{[^}]*\}|\$` + varName + `|\))`)
	bareVar     = regexp.MustCompile(`^\$\{?(` + varName + `)\}?$`)
	sourceCmd   = js(`(?:^|[;&|{(!]|\b(?:then|do|else|if|elif|while|until))\s*(?:\.|source)\s+`)
	ruleStart   = js(`(?:^|[;&|{(!]|\b(?:then|do|else|if|elif|while|until)\s)\s*(?:\.|source)\s+$`)
	sourceAny   = js(`(?:^|[^A-Za-z0-9_./-])(?:\.|source)\s+`)
	assign      = js(`(?:^|[` + jsWS + ` ;&|{(])(?:local\s+|export\s+|readonly\s+)?(` + varName + `)=`)
	simpleRef   = regexp.MustCompile(`^\$(?:(` + varName + `)|\{(` + varName + `)(?:\[[0-9@*]+\])?(:?-(?:\$0|\$\{0\})?|%/\*)?\})$`)
	positional  = regexp.MustCompile(`^\$(?:[1-9]|\{[1-9][^}]*\})$`)
	commentLine = js(`^\s*#`)
	quotes      = regexp.MustCompile(`["']`)
	selfRefs    = regexp.MustCompile(`\$\{BASH_SOURCE(?:\[[0-9@*]+\])?\}|\$BASH_SOURCE\b|\$\{0\}|\$0\b`)
	anyRef      = regexp.MustCompile(`\$\{?(` + varName + `)\}?`)
	substNoise  = js(`2>/dev/null|\bcd\s+-P\b|\b(?:dirname|cd|pwd)\b|&&|\$\(|[)` + jsWS + `;./-]`)
	cdAbsolute  = js(`\bcd\s+(?:-P\s+)?["']?[/.~]`)
	cdWord      = regexp.MustCompile(`\bcd\b`)
	dirnameOrCd = regexp.MustCompile(`dirname|\bcd\b`)
	leadingName = regexp.MustCompile(`^[A-Za-z0-9_./~+-]*`)
)

var noStatements = []string{"else", "end", "elif", "then", "as", "and", "or"}

var selfDirRefs = map[string]bool{"BASH_SOURCE": true, "CLAUDE_PROJECT_DIR": true}

func followedByWord(line string, end int) bool {
	r, _ := utf8.DecodeRuneInString(line[end:])
	return end < len(line) && !jsSpace(r)
}

// assignValue is the rest of the line after `NAME=`, as the JS lookahead
// `(?=(\S.*)$)` captures it: non-space first, and no line terminator after.
func assignValue(line string, end int) (string, bool) {
	rest := line[end:]
	if !followedByWord(line, end) || strings.ContainsAny(rest, "\r\u2028\u2029") {
		return "", false
	}
	return rest, true
}

func unquoteWord(s string) string {
	return quotes.ReplaceAllString(s, "")
}

func jsTrim(s string) string {
	return strings.TrimFunc(s, jsSpace)
}

func firstShellWord(s string) string {
	var stack []rune
	for i := 0; i < len(s); {
		c, size := utf8.DecodeRuneInString(s[i:])
		next := i + size
		var top rune
		if len(stack) > 0 {
			top = stack[len(stack)-1]
		}
		switch {
		case top == '\'':
			if c == '\'' {
				stack = stack[:len(stack)-1]
			}
		case c == '\\':
			_, skip := utf8.DecodeRuneInString(s[next:])
			next += skip
		case c == '$' && next < len(s) && s[next] == '(':
			stack = append(stack, '(')
			next++
		case top == '"':
			if c == '"' {
				stack = stack[:len(stack)-1]
			}
		case c == '"' || c == '\'' || c == '(':
			stack = append(stack, c)
		case c == ')':
			if len(stack) == 0 {
				return s[:i]
			}
			stack = stack[:len(stack)-1]
		case len(stack) == 0 && (jsSpace(c) || strings.ContainsRune(";&|", c)):
			return s[:i]
		}
		i = next
	}
	return s
}

func splitRef(expr string) (prefix, tail string) {
	e := unquoteWord(expr)
	m := lastRef.FindString(e)
	if m == "" {
		return "", e
	}
	return m, strings.TrimLeft(e[len(m):], "/")
}

func resolvePath(base, p string) string {
	if !filepath.IsAbs(p) {
		p = filepath.Join(base, p)
	}
	if abs, err := filepath.Abs(p); err == nil {
		return abs
	}
	return filepath.Clean(p)
}

func within(base, dir string) bool {
	r, err := filepath.Rel(dir, base)
	return err == nil && (r == "." || (!strings.HasPrefix(r, "..") && !filepath.IsAbs(r)))
}

type closureScan struct {
	isFile  func(string) bool
	fileDir string
	root    string
	assigns map[string][]string
}

func (s *closureScan) assignedInside(v string, depth int) bool {
	if len(s.assigns[v]) == 0 {
		return false
	}
	b := s.prefixBases("$"+v, depth+1)
	if b == nil {
		return false
	}
	for _, x := range b {
		if !within(x, s.root) && !within(x, s.fileDir) {
			return false
		}
	}
	return true
}

func countUps(prefix string) int {
	n := 0
	for i := 0; i+3 <= len(prefix); i++ {
		if prefix[i:i+3] != "/.." {
			continue
		}
		if j := i + 3; j == len(prefix) || strings.ContainsRune("/\"' \t\n\r\f\v)", rune(prefix[j])) {
			n++
		}
	}
	return n
}

func (s *closureScan) isSelfDirSubst(prefix string, depth int) bool {
	if !strings.HasPrefix(prefix, "$(") || !dirnameOrCd.MatchString(prefix) {
		return false
	}
	if cdAbsolute.MatchString(prefix) || len(cdWord.FindAllString(prefix, -1)) > 1 {
		return false
	}
	if ups := countUps(prefix); ups > 0 {
		up := s.fileDir
		for range ups {
			up = filepath.Dir(up)
		}
		if !within(up, s.root) {
			return false
		}
	}
	selfRef := false
	rest := selfRefs.ReplaceAllStringFunc(prefix, func(string) string {
		selfRef = true
		return ""
	})
	rest = anyRef.ReplaceAllStringFunc(rest, func(all string) string {
		v := anyRef.FindStringSubmatch(all)[1]
		if !s.assignedInside(v, depth) {
			return all
		}
		selfRef = true
		return ""
	})
	rest = substNoise.ReplaceAllString(rest, "")
	return selfRef && rest == ""
}

func (s *closureScan) prefixBases(prefix string, depth int) []string {
	self := []string{s.fileDir, s.root}
	if depth > 4 {
		return nil
	}
	if prefix == "" || positional.MatchString(prefix) || s.isSelfDirSubst(prefix, depth) {
		return self
	}
	m := simpleRef.FindStringSubmatch(prefix)
	if m == nil {
		return nil
	}
	name := m[1] + m[2]
	if m[3] == "%/*" && name != "BASH_SOURCE" {
		return nil
	}
	values, ok := s.assigns[name]
	if !ok {
		if selfDirRefs[name] {
			return self
		}
		return nil
	}
	var bases []string
	for _, value := range values {
		if positional.MatchString(unquoteWord(value)) {
			bases = append(bases, self...)
			continue
		}
		p, tail := splitRef(value)
		var inner []string
		if own := simpleRef.FindStringSubmatch(p); len(own) == 4 && own[1]+own[2] == name {
			if selfDirRefs[name] {
				inner = self
			}
		} else {
			inner = s.prefixBases(p, depth+1)
		}
		if inner == nil {
			return nil
		}
		for _, b := range inner {
			bases = append(bases, resolvePath(b, tail))
		}
	}
	return bases
}

func isFile(p string) bool {
	st, err := os.Stat(p)
	return err == nil && st.Mode().IsRegular()
}

func (s *closureScan) resolveSourceArg(arg string) (hits []string, bad bool) {
	all := []string{arg}
	if m := bareVar.FindStringSubmatch(unquoteWord(arg)); m != nil {
		all = s.assigns[m[1]]
		var exprs []string
		for _, v := range all {
			if strings.HasSuffix(unquoteWord(v), ".sh") {
				exprs = append(exprs, v)
			}
		}
		bad = len(exprs) != len(all)
		all = exprs
	}
	seen := map[string]bool{}
	for _, expr := range all {
		prefix, tail := splitRef(expr)
		if !strings.HasSuffix(tail, ".sh") {
			continue
		}
		bases := s.prefixBases(prefix, 0)
		if bases == nil {
			bad = true
			continue
		}
		for _, b := range bases {
			if c := resolvePath(b, tail); s.isFile(c) && !seen[c] {
				seen[c] = true
				hits = append(hits, c)
			}
		}
	}
	return hits, bad
}

type Closure struct {
	Libs       []string
	Unresolved []string
}

// undecided gives the first statement the program does not resolve.
func (c Closure) undecided() (string, bool) {
	if len(c.Unresolved) > 0 {
		return c.Unresolved[0], true
	}
	return "", false
}

func SourcedClosure(file, root string) (Closure, error) {
	raw, err := os.ReadFile(file) //nolint:gosec // G304: the parity oracle's corpus of project scripts.
	if err != nil {
		return Closure{}, err
	}
	return sourcedClosure(raw, file, root, isFile), nil
}

// sourcedClosure scans raw, the verified bytes of file, so that what is
// scanned is what was checked.
func sourcedClosure(raw []byte, file, root string, isFile func(string) bool) Closure {
	return scanSources(raw, file, root, isFile, false)
}

// The scan looks at one line at a time, so no expression matches across a line
// break. Each of the three below is false only for a line on which its
// expression can't match; it looks at the whole line.

// isComment is commentLine without the expression.
func isComment(line string) bool {
	return strings.HasPrefix(strings.TrimLeftFunc(line, jsSpace), "#")
}

// assign has a varName and then a literal =, so a letter, a digit or _ stands before a =.
func mayAssign(line string) bool {
	for i := 1; i < len(line); i++ {
		if c := line[i-1]; line[i] == '=' && (c == '_' || '0' <= c && c <= '9' || 'A' <= c && c <= 'Z' || 'a' <= c && c <= 'z') {
			return true
		}
	}
	return false
}

// sourceCmd and sourceAny both have (?:\.|source)\s+, so white space stands after a dot or after "source".
func maySource(line string) bool {
	for _, word := range []string{".", "source"} {
		for rest := line; ; {
			_, after, found := strings.Cut(rest, word)
			if !found {
				break
			}
			if r, _ := utf8.DecodeRuneInString(after); jsSpace(r) {
				return true
			}
			rest = after
		}
	}
	return false
}

// isStatement says whether the word after "." or "source" can name a file: its
// leading run of name characters holds a letter, a digit or _, and is no word
// of the shell's or of a sentence.
func isStatement(word string) bool {
	lead := leadingName.FindString(word)
	return strings.ContainsFunc(lead, isNameRune) && !slices.Contains(noStatements, lead)
}

func isNameRune(r rune) bool {
	return r == '_' || '0' <= r && r <= '9' || 'A' <= r && r <= 'Z' || 'a' <= r && r <= 'z'
}

var continues = regexp.MustCompile(`(?:^|[^\\])(?:\\\\)*\\$`)

var breaksSource = js(`(?:^|[^A-Za-z0-9_./-])(?:\.|source)(?:\s+(?:"[^"\\]*|'[^'\\]*|[^` + jsWS + `\\"']*(?:"[^"\\]*)?))?\\$`)

// A source statement may go on over a line continuation. It is read joined as
// well, never instead, so nothing the line-by-line scan finds is lost.
func continuedSources(raw []string) []string {
	var out []string
	for i := 0; i < len(raw); i++ {
		if !strings.HasSuffix(raw[i], `\`) || isComment(raw[i]) || !breaksSource.MatchString(raw[i]) {
			continue
		}
		var line strings.Builder
		j := i
		for continues.MatchString(raw[j]) && j+1 < len(raw) {
			line.WriteString(raw[j][:len(raw[j])-1])
			j++
		}
		if j > i {
			line.WriteString(raw[j])
			out = append(out, line.String())
		}
	}
	return out
}

// scanSources with every asks each expression about every line. Only a test
// does that, to compare.
func scanSources(raw []byte, file, root string, isFile func(string) bool, every bool) Closure {
	var lines []string
	for l := range strings.SplitSeq(string(raw), "\n") {
		if every && !commentLine.MatchString(l) || !every && !isComment(l) {
			lines = append(lines, l)
		}
	}
	s := &closureScan{isFile: isFile, fileDir: filepath.Dir(file), root: root, assigns: map[string][]string{}}
	read := slices.Concat(lines, continuedSources(strings.Split(string(raw), "\n")))
	if !every && !slices.ContainsFunc(read, maySource) {
		return Closure{}
	}
	for _, l := range lines {
		if !every && !mayAssign(l) {
			continue
		}
		for _, m := range assign.FindAllStringSubmatchIndex(l, -1) {
			if v, ok := assignValue(l, m[1]); ok {
				name := l[m[2]:m[3]]
				s.assigns[name] = append(s.assigns[name], firstShellWord(v))
			}
		}
	}
	var out Closure
	seen := map[string]bool{}
	add := func(hits []string) {
		for _, h := range hits {
			if !seen[h] {
				seen[h] = true
				out.Libs = append(out.Libs, h)
			}
		}
	}
	for _, l := range read {
		if !every && !maySource(l) {
			continue
		}
		for _, m := range sourceCmd.FindAllStringIndex(l, -1) {
			if !followedByWord(l, m[1]) {
				continue
			}
			arg := firstShellWord(l[m[1]:])
			word := unquoteWord(arg)
			// The rule for a statement, built from D2 of the page at sum
			// 75200aab9d6b9d812e34753faa2135a4b7dc9571ffc8a2a6e5d59019eaf26f3f.
			// (1) "." or "source" counts where a command can begin: at the line
			// start, after ; & | { ( !, or after a shell keyword and white space.
			// (2) A word with $, or an absolute one ending in .sh, is resolved; a
			// relative one ending in .sh without $ is always unresolved.
			// (3) Any other word is unresolved, unless it is no statement and no
			// file of that name lies beside the check or in the project root.
			variable := strings.Contains(word, "$")
			if !variable && !strings.HasSuffix(word, ".sh") {
				if isFile(resolvePath(s.fileDir, word)) || isFile(resolvePath(root, word)) ||
					isStatement(word) && ruleStart.MatchString(l[:m[1]]) {
					out.Unresolved = append(out.Unresolved, jsTrim(l))
				}
				continue
			}
			hits, bad := s.resolveSourceArg(arg)
			if bad || len(hits) == 0 || !variable && !filepath.IsAbs(word) && ruleStart.MatchString(l[:m[1]]) {
				out.Unresolved = append(out.Unresolved, jsTrim(l))
			}
			add(hits)
		}
		for _, m := range sourceAny.FindAllStringIndex(l, -1) {
			if !followedByWord(l, m[1]) {
				continue
			}
			arg := firstShellWord(l[m[1]:])
			if !strings.HasSuffix(unquoteWord(arg), ".sh") {
				continue
			}
			hits, _ := s.resolveSourceArg(arg)
			add(hits)
		}
	}
	return out
}

// A helper can be executed directly, passed to an interpreter, or assigned
// to a variable first. Follow literal paths relative to the script directory.
// Keep these separate from the source-only parity oracle.
const sourceDir = `\$\{BASH_SOURCE(?:\[0\])?%/\*\}`

var sourceDirRef = regexp.MustCompile(sourceDir)

// The ways one folder variable is set from another, read on the unquoted value.
const folderRef = `\$\{?(` + varName + `)\}?(/[[:alnum:]_./-]*)?`

var fromFolder = []struct {
	re *regexp.Regexp
	of func(string) string
}{
	{regexp.MustCompile(`^` + folderRef + `$`), filepath.Clean},
	{regexp.MustCompile(`^\$\(\s*cd\s+(?:-P\s+)?(?:--\s+)?` + folderRef + `(?:\s+2>/dev/null)?\s*&&\s*pwd(?:\s+2>/dev/null)?\s*\)$`), filepath.Clean},
	{regexp.MustCompile(`^\$\(\s*dirname\s+(?:--\s+)?` + folderRef + `\s*\)$`), filepath.Dir},
}
var siblingPath = regexp.MustCompile(
	`(\b(?:bash|sh|exec|node|python3)(?:\s+-[[:alpha:]]+)*\s+"?)?` +
		`(?:` + sourceDir + `|\$\(dirname\s+"?(?:\$0|\$\{BASH_SOURCE\[0\]\})"?\)|\$\{?(` + varName + `)\}?)/` +
		`([[:alnum:]_./-]+\.(?:sh|[cm]?js|py)|test-run-guard)\b`)

// mayStart is false only for a line on which siblingPath can't match: that has
// a $, and a / before the name of a program.
func mayStart(line string) bool {
	if !strings.Contains(line, "$") || !strings.Contains(line, "/") {
		return false
	}
	return strings.Contains(line, ".sh") || strings.Contains(line, "js") || strings.Contains(line, ".py") || strings.Contains(line, "test-run-guard")
}

func assignments(line string) [][]int {
	if !mayAssign(line) {
		return nil
	}
	return assign.FindAllStringSubmatchIndex(line, -1)
}

// siblingHelpers lists the helpers body starts. It holds, per variable, the
// folders its assignments name: the check's own, and those set from a variable
// already held. A variable set from itself is not followed, as it would grow
// with every such line. Outside the check's own folder an unpinned name that is
// no file is left out: it may be a message's text.
func siblingHelpers(body []byte, file, root string, pins map[string]string, exists func(string) bool) []string {
	scan := closureScan{fileDir: filepath.Dir(file), root: root}
	dirs := map[string][]string{}
	hold := func(name, dir string) {
		if !slices.Contains(dirs[name], dir) {
			dirs[name] = append(dirs[name], dir)
		}
	}
	var helpers []string
	for line := range strings.SplitSeq(string(body), "\n") {
		if isComment(line) {
			continue
		}
		for _, m := range assignments(line) {
			name := line[m[2]:m[3]]
			value := unquoteWord(firstShellWord(line[m[1]:]))
			value = sourceDirRef.ReplaceAllLiteralString(value, "$0")
			value = strings.ReplaceAll(value, "pwd -P", "pwd")
			if value == "$0" || countUps(value) == 0 && scan.isSelfDirSubst(value, 0) {
				hold(name, scan.fileDir)
				continue
			}
			for _, form := range fromFolder {
				ref := form.re.FindStringSubmatch(value)
				if ref == nil || ref[1] == name {
					continue
				}
				for _, dir := range dirs[ref[1]] {
					hold(name, form.of(filepath.Join(dir, ref[2])))
				}
			}
		}
		if !mayStart(line) {
			continue
		}
		for _, m := range siblingPath.FindAllStringSubmatch(line, -1) {
			bases := []string{scan.fileDir}
			if m[2] != "" {
				bases = dirs[m[2]]
			}
			for _, base := range bases {
				helper := filepath.Join(base, m[3])
				rel, inside := under(helper, root)
				// A guard can try several installation layouts. Include every
				// pinned alternative, even if deleted, and reject local additions.
				if inside && !guardData.MatchString(rel) && (pins[rel] != "" || pinned(rel) && (m[1] != "" && base == scan.fileDir || exists(helper))) {
					helpers = append(helpers, helper)
				}
			}
		}
	}
	return helpers
}
