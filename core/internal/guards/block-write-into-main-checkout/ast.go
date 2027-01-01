package maincheckout

import (
	"slices"
	"strings"
	"unicode"

	"himmel/core/internal/shell"
)

type astState struct {
	cwds  []string
	unres bool
	stack []astFolder
	mut   []string
	jail  bool
}

type astFolder struct {
	cwds  []string
	unres bool
}

type astRecord struct {
	kind   string
	fields []string
	state  astState
}

type astDir struct {
	enters bool
	canon  string
}

type astEngine struct {
	home                   string
	homeTaint, cdpathTaint bool
	cwd                    string
	dirs                   map[string]astDir
}

type astFault struct{}

func (g *guard) astRun(body string, st astState, depth int) {
	const kind = "ast-unresolved"
	if depth > 4 {
		g.deny(kind, "(shell body)", "(shell bodies nested deeper than 4)", "")
	}
	if g.lookPath("shfmt") == "" {
		g.deny(kind, "(shfmt not on PATH. Install shfmt: brew install shfmt (macOS), sudo apt-get install -y shfmt (Ubuntu), sudo pacman -S shfmt (Arch). A station install goes to a test VM first.)", "", "")
	}
	e := &astEngine{
		home:        toUTF8(g.home),
		homeTaint:   g.homeTaint || g.home == "",
		cdpathTaint: g.cdpathTaint,
		cwd:         toUTF8(g.cwd),
		dirs:        map[string]astDir{},
	}
	file, err := shell.Parse(strings.NewReader(body))
	if err != nil {
		g.deny(kind, body, "(shfmt could not parse it)", "")
	}
	list, err := shell.ModelCommand(file, shell.Env{Home: e.home, HomeTaint: e.homeTaint})
	if err != nil {
		g.deny(kind, body, "(the tree holds a node the engine does not model)", "")
	}
	var records []astRecord
	for round := 1; ; round++ {
		var ok bool
		if records, ok = e.records(list, st); !ok {
			g.deny(kind, body, "(the tree holds a node the engine does not model)", "")
		}
		if round > 4 {
			break
		}
		need := false
		for _, r := range records {
			if r.kind != "needpath" {
				continue
			}
			p := r.fields[0]
			c, ok := g.canon(p, true)
			if !ok {
				c = p
			}
			e.dirs[p] = astDir{g.isDir(p) && g.searchable(p), strings.TrimSuffix(c, "/")}
			need = true
		}
		if !need {
			break
		}
	}
	for _, r := range records {
		f := r.fields
		switch r.kind {
		case "chk":
			g.checkAbs(f[0], f[1], f[2])
		case "deny":
			g.deny(f[0], f[1], f[2], "")
		case "cwd":
			g.checkCommitFolder(f[0])
		case "root":
			g.chroot = f[0]
		case "reparse":
			g.astRun(f[0], r.state, depth+1)
		case "dird":
			dir, raw, isDir, dirMode, childMode, nameMode := f[0], f[1], f[2], f[3], f[4], f[5]
			if isDir != "1" && !g.isDir(dir) {
				g.checkAbs(dir, raw, nameMode)
				continue
			}
			g.checkAbs(dir, raw, dirMode)
			for _, name := range f[6:] {
				if name != "" {
					g.checkAbs(strings.TrimSuffix(dir, "/")+"/"+name, raw, childMode)
				}
			}
		}
	}
}

func (e *astEngine) records(list []shell.Statement, st astState) (out []astRecord, ok bool) {
	defer func() {
		switch r := recover().(type) {
		case nil:
		case astFault:
			out, ok = nil, false
		default:
			panic(r)
		}
	}()
	out, _ = e.list(list, st)
	for i, r := range out {
		if slices.ContainsFunc(r.fields, func(f string) bool { return strings.ContainsAny(f, "\x1e\x1f") }) {
			out[i] = denyRecord("ast-unresolved", "(shell body)", "(a raw 0x1e or 0x1f byte, the engine's record separators)")
		}
	}
	return out, true
}

func denyRecord(kind, raw, resolved string) astRecord {
	return astRecord{kind: "deny", fields: []string{kind, raw, resolved}}
}

func denies(kind, raw, resolved string) []astRecord {
	return []astRecord{denyRecord(kind, raw, resolved)}
}

type operand struct {
	lit        bool
	amb        bool
	value, raw string
	glob       bool
	globPrefix string
	prefix     string
	dynFirst   bool
	reason     string
	why        string
	subs       [][]shell.Statement
}

func (o *operand) text() string {
	if o.lit {
		return o.value
	}
	return ""
}

func (o *operand) shown() string {
	if o.lit {
		return o.value
	}
	return o.raw
}

func (o *operand) plain() bool { return o.lit && !o.glob }

func operands(w *shell.Word) []*operand {
	if w.Type != "lit" {
		o := &operand{amb: w.Type == "amb", raw: w.Raw, reason: w.Ambiguity, why: w.Why, subs: w.Subs}
		if w.Prefix != nil {
			o.prefix = *w.Prefix
		}
		o.dynFirst = w.DynamicFirst != nil && *w.DynamicFirst
		return []*operand{o}
	}
	out := make([]*operand, len(w.Values))
	for i, v := range w.Values {
		o := &operand{lit: true, value: v.Text, raw: w.Raw, glob: v.Glob}
		if len(w.Values) > 1 {
			o.raw = v.Text
		}
		if v.GlobPrefix != nil {
			o.globPrefix = *v.GlobPrefix
		}
		out[i] = o
	}
	return out
}

func allOperands(words []shell.Word) []*operand {
	var out []*operand
	for i := range words {
		out = append(out, operands(&words[i])...)
	}
	return out
}

func makeOperand(s string, glob bool) *operand {
	o := &operand{lit: true, value: s, raw: s, glob: glob}
	if glob {
		o.globPrefix = "./"
		if p := astGlobTail.ReplaceAllString(s, "$1"); strings.Contains(p, "/") {
			o.globPrefix = p[:strings.LastIndexByte(p, '/')+1]
		}
	}
	return o
}

func skipRunes(s string, n int) string {
	for i := range s {
		if n == 0 {
			return s[i:]
		}
		n--
	}
	return ""
}

func (o *operand) tail(n int) *operand {
	switch {
	case o.lit:
		v := skipRunes(o.value, n)
		return makeOperand(v, o.glob && strings.ContainsAny(v, "*?["))
	case o.amb:
		return o
	}
	t := *o
	t.prefix, t.raw = skipRunes(o.prefix, n), skipRunes(o.raw, n)
	t.dynFirst = t.prefix == ""
	return &t
}

func operandAt(a []*operand, i int) *operand {
	if i < len(a) {
		return a[i]
	}
	return nil
}

func operandsFrom(a []*operand, i int) []*operand { return a[min(i, len(a)):] }

func texts(a []*operand) []string {
	out := make([]string, len(a))
	for i, o := range a {
		out[i] = o.text()
	}
	return out
}

func join(a []*operand, pick func(*operand) string) string {
	out := make([]string, len(a))
	for i, o := range a {
		out[i] = pick(o)
	}
	return strings.Join(out, " ")
}

func written(o *operand) string { return o.raw }

func known(a []*operand) bool {
	return !slices.ContainsFunc(a, func(o *operand) bool { return !o.lit })
}

func lastPart(p string) (string, bool) { return p[strings.LastIndexByte(p, '/')+1:], p != "" }

func lastIs(p string, names ...string) bool {
	b, ok := lastPart(p)
	return ok && oneOf(b, names...)
}

func isAbs(p string) bool {
	return strings.HasPrefix(p, "/") || len(p) > 2 && isLetter(p[0]) && p[1] == ':' && (p[2] == '/' || p[2] == '\\')
}

func isLetter(c byte) bool { return 'a' <= c|0x20 && c|0x20 <= 'z' }

func withoutSlashes(p string) string {
	if s, ok := strings.CutSuffix(p, "\n"); ok && strings.HasSuffix(s, "/") {
		return trimSlashes(s) + "\n"
	}
	return trimSlashes(p)
}

func joinPath(base, p string) string {
	if isAbs(p) {
		return p
	}
	return withoutSlashes(base) + "/" + p
}

func control(s string) bool {
	return strings.ContainsFunc(s, func(r rune) bool { return r < ' ' || r == 0x7f })
}

func followed(v, mode string) string {
	if mode == entry && astDirName.MatchString(v) {
		return follow
	}
	return mode
}

func sortedSet(lists ...[]string) []string {
	all := slices.Concat(lists...)
	slices.Sort(all)
	return slices.Compact(all)
}

func (e *astEngine) bases(st astState) []string {
	if st.jail {
		return sortedSet(st.cwds)
	}
	return sortedSet(st.cwds, []string{e.cwd})
}

func (e *astEngine) target(o *operand, mode string, st astState) []astRecord {
	check := func(p, mode string) []astRecord {
		switch {
		case isAbs(p):
			return []astRecord{{kind: "chk", fields: []string{p, o.raw, mode}}}
		case st.unres:
			return denies("unresolved-cd", o.raw, p)
		}
		var out []astRecord
		for _, b := range e.bases(st) {
			out = append(out, astRecord{kind: "chk", fields: []string{joinPath(b, p), o.raw, mode}})
		}
		return out
	}
	switch {
	case o.amb:
		return denies(o.reason, o.raw, o.why)
	case !o.lit:
		if i := strings.LastIndexByte(o.prefix, '/'); i >= 0 {
			return check(o.prefix[:i+1], follow)
		}
		if o.dynFirst {
			return nil
		}
		return check("./", follow)
	case o.value == "":
		return nil
	case control(o.value):
		return denies("ast-unresolved", o.raw, "a control byte in the target")
	case o.glob:
		return check(o.globPrefix, follow)
	}
	return check(o.value, followed(o.value, mode))
}

func (e *astEngine) targets(a []*operand, mode string, st astState) []astRecord {
	var out []astRecord
	for _, o := range a {
		out = append(out, e.target(o, mode, st)...)
	}
	return out
}

func (e *astEngine) absolute(v string, st astState) []string {
	if isAbs(v) {
		return []string{v}
	}
	if st.unres {
		return nil
	}
	var out []string
	for _, b := range e.bases(st) {
		out = append(out, joinPath(b, v))
	}
	return out
}

func merge(a, b astState) astState {
	a.mut = sortedSet(a.mut, b.mut)
	if a.unres || b.unres {
		a.unres = true
		return a
	}
	a.cwds = sortedSet(a.cwds, b.cwds)
	a.unres = len(a.cwds) > 8
	return a
}

func lost(st astState) astState {
	st.unres = true
	return st
}

func (e *astEngine) onto(v string, st astState) []string {
	if isAbs(v) {
		return []string{v}
	}
	out := make([]string, len(st.cwds))
	for i, c := range st.cwds {
		out[i] = joinPath(c, v)
	}
	return out
}

func (e *astEngine) chdir(o *operand, st astState) astState {
	if st.unres || !o.plain() || control(o.value) || e.cdpathTaint && !astDotted.MatchString(o.value) {
		return lost(st)
	}
	st.cwds = e.onto(o.value, st)
	return st
}

func (e *astEngine) homeOperand() *operand {
	if e.homeTaint {
		return &operand{amb: true, raw: "~", reason: "home-reassigned"}
	}
	return makeOperand(e.home, false)
}

func silent(r shell.Redirect) bool {
	if r.FD != nil && !oneOf(*r.FD, "0", "1", "2") || !oneOf(r.Op, ">", ">>", "<", "&>", ">|") || r.Word == nil {
		return false
	}
	o := operands(r.Word)
	return len(o) == 1 && o[0].lit && o[0].value == "/dev/null"
}

func (e *astEngine) canonOf(p string) string {
	if d, ok := e.dirs[p]; ok {
		return d.canon
	}
	return p
}

func (e *astEngine) changed(p string, st astState) bool {
	c := e.canonOf(p)
	for _, m := range st.mut {
		if m == "*" {
			return true
		}
		for _, x := range []string{m, e.canonOf(m)} {
			if strings.HasPrefix(p+"/", x+"/") || strings.HasPrefix(c+"/", x+"/") {
				return true
			}
		}
	}
	return false
}

func (e *astEngine) cdTo(o *operand, st astState, physical, extra bool, redirs []shell.Redirect) ([]astRecord, astState) {
	v := o.text()
	switch {
	case st.jail, !o.plain(), control(v), !isAbs(v) && st.unres, extra,
		slices.ContainsFunc(redirs, func(r shell.Redirect) bool { return !silent(r) }),
		e.cdpathTaint && !astDotted.MatchString(v),
		physical && strings.Contains("/"+v+"/", "/../"):
		return nil, lost(st)
	}
	paths := e.onto(v, st)
	var need []astRecord
	for _, p := range paths {
		if _, ok := e.dirs[p]; !ok {
			need = append(need, needs(p))
		}
	}
	if need != nil {
		return need, lost(st)
	}
	for _, p := range paths {
		if !e.dirs[p].enters || e.changed(p, st) {
			return nil, lost(st)
		}
	}
	st.cwds, st.unres = paths, false
	return nil, st
}

func needs(p string) astRecord { return astRecord{kind: "needpath", fields: []string{p}} }

func (e *astEngine) changes(a []*operand, st astState) []string {
	verb := -1
	finds, acts := false, false
	for i, o := range a {
		if !o.lit {
			continue
		}
		if lastIs(o.value, "xargs") || strings.ContainsFunc(o.value, unicode.IsSpace) && astChanging.MatchString(o.value) {
			return []string{"*"}
		}
		finds = finds || lastIs(o.value, "find")
		acts = acts || oneOf(o.value, "-delete", "-exec", "-execdir", "-ok", "-okdir")
		if verb < 0 && lastIs(o.value, "rm", "rmdir", "mv", "chmod", "unlink", "rename", "chown", "chgrp", "setfacl") {
			verb = i
		}
	}
	if finds && acts {
		return []string{"*"}
	}
	if verb < 0 {
		return nil
	}
	var out []string
	ended := false
	for _, o := range a[verb+1:] {
		v := o.text()
		switch {
		case !ended && v == "--":
			ended = true
		case o.lit && v == "", !ended && strings.HasPrefix(v, "-"):
		case !o.plain(), st.unres && !isAbs(v):
			out = append(out, "*")
		default:
			for _, p := range e.absolute(v, st) {
				if p = withoutSlashes(p); p == "" {
					p = "/"
				}
				out = append(out, p)
			}
		}
	}
	return out
}

func bodyRecord(text string, literal bool, st astState) []astRecord {
	switch {
	case literal:
		return []astRecord{{kind: "reparse", fields: []string{text}, state: st}}
	case astWriting.MatchString(text):
		return denies("unsafe-interp-body", text, "")
	}
	return nil
}

func readsFile(s *shell.Statement) bool {
	if s.Cmd == nil {
		return slices.ContainsFunc(s.Redirs, func(r shell.Redirect) bool { return r.Op == "<" })
	}
	if s.Cmd.Kind != "call" || len(s.Cmd.Argv) == 0 {
		return false
	}
	first := func(w shell.Word) string {
		if len(w.Values) == 0 {
			return ""
		}
		return w.Values[0].Text
	}
	name, _ := lastPart(first(s.Cmd.Argv[0]))
	if readerSet.has(name) {
		return true
	}
	if name != "git" {
		return false
	}
	for _, w := range s.Cmd.Argv[1:] {
		if v := first(w); !strings.HasPrefix(v, "-") {
			return gitReaderSet.has(v)
		}
	}
	return false
}

func anyStatement(list []shell.Statement, pick func(*shell.Statement) bool) bool {
	inWord := func(w *shell.Word) bool {
		return w != nil && slices.ContainsFunc(w.Subs, func(l []shell.Statement) bool { return anyStatement(l, pick) })
	}
	inWords := func(ws []shell.Word) bool {
		return slices.ContainsFunc(ws, func(w shell.Word) bool { return inWord(&w) })
	}
	for i := range list {
		s := &list[i]
		if pick(s) {
			return true
		}
		for _, r := range s.Redirs {
			if inWord(r.Word) || r.Here != nil && inWords(r.Here.Words) {
				return true
			}
		}
		c := s.Cmd
		if c == nil {
			continue
		}
		if inWords(c.Argv) || inWords(c.Words) || anyStatement(c.Body, pick) {
			return true
		}
		for _, a := range c.Assigns {
			if inWord(a.Word) || inWords(a.Array) {
				return true
			}
		}
		for _, x := range []*shell.Statement{c.X, c.Y} {
			if x != nil && anyStatement([]shell.Statement{*x}, pick) {
				return true
			}
		}
		if slices.ContainsFunc(c.Bodies, func(l []shell.Statement) bool { return anyStatement(l, pick) }) {
			return true
		}
	}
	return false
}

func storedBody(a []*operand) []astRecord {
	for _, o := range a {
		if o.lit {
			continue
		}
		if astVariable.MatchString(o.raw) ||
			slices.ContainsFunc(o.subs, func(l []shell.Statement) bool { return anyStatement(l, readsFile) }) {
			return denies("unsafe-interp-body", o.raw, "a shell body read from a variable or from file data")
		}
	}
	return nil
}

func body(o *operand, st astState) []astRecord {
	return append(bodyRecord(o.shown(), o.lit, st), storedBody([]*operand{o})...)
}

func bodyOf(a []*operand, st astState) []astRecord {
	return append(bodyRecord(join(a, (*operand).shown), known(a), st), storedBody(a)...)
}

func (e *astEngine) list(l []shell.Statement, st astState) ([]astRecord, astState) {
	var out []astRecord
	for i := range l {
		var r []astRecord
		r, st = e.statement(&l[i], st)
		out = append(out, r...)
	}
	return out, st
}

func ownWords(s *shell.Statement) []*shell.Word {
	var out []*shell.Word
	add := func(ws []shell.Word) {
		for i := range ws {
			out = append(out, &ws[i])
		}
	}
	for _, r := range s.Redirs {
		if r.Word != nil {
			out = append(out, r.Word)
		}
		if r.Here != nil {
			add(r.Here.Words)
		}
	}
	if s.Cmd == nil {
		return out
	}
	switch s.Cmd.Kind {
	case "call":
		add(s.Cmd.Argv)
		for _, a := range s.Cmd.Assigns {
			if a.Word != nil {
				out = append(out, a.Word)
			}
			add(a.Array)
		}
	case "compound", "other":
		add(s.Cmd.Words)
	}
	return out
}

func writes(r shell.Redirect) bool {
	if r.Op != ">&" {
		return oneOf(r.Op, ">", ">>", ">|", "&>", "&>>", "<>")
	}
	return len(r.Word.Values) == 0 || !astDescriptor.MatchString(r.Word.Values[0].Text)
}

func (e *astEngine) statement(s *shell.Statement, st astState) ([]astRecord, astState) {
	var out []astRecord
	mut := slices.Clone(st.mut)
	for _, w := range ownWords(s) {
		for _, sub := range w.Subs {
			r, after := e.list(sub, st)
			out = append(out, r...)
			mut = append(mut, after.mut...)
		}
	}
	st.mut = sortedSet(mut)
	for _, r := range s.Redirs {
		if writes(r) {
			out = append(out, e.targets(operands(r.Word), follow, st)...)
		}
	}
	if s.Cmd == nil {
		return out, st
	}
	r, after := e.command(s, st)
	out = append(out, r...)
	if s.Background {
		return out, st
	}
	return out, after
}

func (e *astEngine) command(s *shell.Statement, st astState) ([]astRecord, astState) {
	c := s.Cmd
	switch c.Kind {
	case "call":
		a := allOperands(c.Argv)
		out, after := e.call(a, s.Redirs, st)
		changed := e.changes(a, st)
		for _, m := range changed {
			if _, ok := e.dirs[m]; !ok && m != "*" {
				out = append(out, needs(m))
			}
		}
		after.mut = sortedSet(after.mut, changed)
		return out, after
	case "and", "or":
		x, stX := e.statement(c.X, st)
		start := stX
		if c.Kind == "or" {
			start = merge(st, stX)
		}
		y, stY := e.statement(c.Y, start)
		return append(x, y...), merge(st, merge(stX, stY))
	case "pipe":
		x, _ := e.statement(c.X, st)
		y, stY := e.statement(c.Y, st)
		return append(x, y...), merge(st, stY)
	case "sub":
		out, _ := e.list(c.Body, st)
		return out, st
	case "block":
		return e.list(c.Body, st)
	case "compound":
		first := st
		for _, b := range c.Bodies {
			_, after := e.list(b, st)
			first = merge(first, after)
		}
		var out []astRecord
		last := first
		for _, b := range c.Bodies {
			r, after := e.list(b, first)
			out = append(out, r...)
			last = merge(last, after)
		}
		return out, last
	case "wrap":
		out, after := e.list(c.Body, st)
		switch {
		case c.Type == "CoprocClause":
			after = st
		case c.Posix != nil && *c.Posix:
			after = merge(st, after)
		}
		return out, after
	}
	return nil, st
}
