// Package quietrun answers as scripts/hooks/require-quiet-run.sh.
package quietrun

import (
	"os"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

const (
	name = "require-quiet-run: "
	// The largest single argument Linux hands to a program, without its end byte.
	maxArgument = 128<<10 - 1
)

var (
	heredocIntro = shell.NewERE(`(^|[^<])<<(-)?[[:space:]]*('([^']*)'|"([^"]*)"|(\\?)([A-Za-z0-9_.-]+))`)
	shellFed     = shell.NewERE(`^(bash|sh|zsh|source|\.)([[:space:]]|$)`)

	pgrepWait = shell.NewERE(`(^|[^[:alnum:]_-])(until[[:space:]]+![^;]*|while[[:space:]]+([^![:space:]][^;]*)?)pgrep[[:space:]]`)
	pgrepHead = shell.NewERE(`(until[[:space:]]+!|while[[:space:]]+[^![:space:]])[^;]*`)
	pgrepArg  = shell.NewERE(`pgrep[[:space:]]+((-[[:alnum:]]+[[:space:]]+)*)('([^']*)'|"([^"]*)"|([^[:space:];&|)]+))`)

	wrapped       = shell.NewERE(`^[[:space:]]*(bash|sh)[[:space:]]+(\./)?` + quietRun)
	wrappedDirect = shell.NewERE(`^[[:space:]]*\./` + quietRun)
	interpreted   = shell.NewERE(`^[[:space:]]*(bash|sh)[[:space:]]+(\./)?` + suiteFile)
	direct        = shell.NewERE(`^[[:space:]]*\./` + suiteFile)
)

const (
	suiteFile = `(scripts/([[:alnum:]_/-]*/)?test-[[:alnum:]_.-]+\.sh|scripts/ci/run-shell-tests\.sh)`
	quietRun  = `scripts/quiet-run\.sh`
)

type check struct {
	loc     shell.Locale
	missing string
}

func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	warning := ""
	if !readable(input.Dir, beside(input, "hook-jq.sh")) {
		warning = "require-quiet-run.sh: lib/hook-jq.sh missing; jq loads the user library\n"
	}
	d, err = decide(input)
	if err == nil {
		d.Message = warning + d.Message
	}
	return d, err
}

// beside is a library of the script.
func beside(input guards.Input, file string) string {
	script := input.Script
	if script == "" {
		script = input.Root + "/scripts/hooks/require-quiet-run.sh"
	}
	if i := strings.LastIndexByte(script, '/'); i >= 0 {
		return script[:i] + "/lib/" + file
	}
	return "lib/" + file
}

func decide(input guards.Input) (guards.Decision, error) {
	if v, _ := shell.Lookup(input.Env, "QUIET_RUN_BYPASS"); v == "1" {
		return guards.Decision{}, nil
	}
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, nil
	}
	if jqLibrary(input) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	payload, _, _ := strings.Cut(string(input.Payload), "\x00")
	result, nul, err := request(payload)
	if err != nil {
		return guards.Decision{}, nil
	}
	if nul {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	c := check{loc: shell.LocaleFrom(input.Env), missing: missingLibrary(input)}
	return c.inspect(strings.TrimRight(result, "\n"), unwrap.SettingsFrom(input.Env))
}

// jq compiles $HOME/.jq into every program, so what it prints is then unknown.
func jqLibrary(input guards.Input) bool {
	home, ok := shell.Lookup(input.Env, "HOME")
	if !ok {
		var err error
		if home, err = guards.AccountHome(); err != nil {
			return true
		}
	}
	info, err := os.Stat(home + "/.jq")
	return err == nil && !info.IsDir()
}

// request prints what the script's jq call prints; nul says that the call holds
// a NUL, which bash drops with a warning of its own.
func request(payload string) (result string, nul bool, err error) {
	docs, err := hookjson.Stream(payload)
	if err != nil {
		return "", false, err
	}
	result, err = hookjson.Each(docs, func(doc hookjson.Value) (string, error) {
		tool, ok := doc.Get("tool_name")
		if !ok || (tool.Truthy() && tool.Kind != hookjson.String) {
			return "", hookjson.ErrShape
		}
		args, ok := doc.Get("tool_input")
		if !ok {
			return "", hookjson.ErrShape
		}
		cmd, ok := args.Get("command")
		if ok && !cmd.Truthy() {
			cmd, ok = args.Get("cmd")
		}
		if !ok || (cmd.Truthy() && cmd.Kind != hookjson.String) {
			return "", hookjson.ErrShape
		}
		out := tool.Text + "\n" + cmd.Text
		nul = nul || strings.Contains(out, "\x00")
		return out, nil
	})
	return result, nul, err
}

// missingLibrary is what the script says when a file it loads is not there.
func missingLibrary(input guards.Input) string {
	lib := beside(input, "guard-unwrap.sh")
	if readable(input.Dir, lib) && readable(input.Dir, beside(input, "shell-tokenize.sh")) {
		return ""
	}
	return name + "cannot load " + lib + " - failing closed\n"
}

func readable(dir, path string) bool {
	if !strings.HasPrefix(path, "/") {
		path = dir + "/" + path
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	return err == nil && !info.IsDir()
}

// inspect takes what the script's jq call prints: the tool, then the command.
func (c check) inspect(result string, set unwrap.Settings) (guards.Decision, error) {
	tool, cmd, found := strings.Cut(result, "\n")
	if !found {
		cmd = result
	}
	tool = strings.TrimSuffix(tool, "\r")
	cmd = strings.ReplaceAll(cmd, "\r", "")
	if tool != "Bash" || cmd == "" {
		return guards.Decision{}, nil
	}
	if c.loc.Unsure(cmd) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if c.missing != "" {
		return guards.Refuse(c.missing), nil
	}
	var childErr error
	res := unwrap.Run(c.loc, cmd, set, func(child string, next unwrap.Settings) (bool, string) {
		child = hookjson.Repair(child)
		if len(child) > maxArgument || strings.Contains(child, "\x00") {
			childErr = guards.ErrNoAnswer
			return true, ""
		}
		r, err := c.inspect(strings.TrimRight("Bash\n"+child, "\n"), next)
		if err != nil {
			childErr = err
			return true, ""
		}
		return r.Refuse, r.Message
	})
	if childErr != nil {
		return guards.Decision{}, childErr
	}
	if res.Refused {
		return guards.Refuse(res.Message), nil
	}
	return c.scan(cmd)
}

func (c check) scan(cmd string) (guards.Decision, error) {
	stage1 := strings.TrimRight(c.stripHeredocBodies(cmd), "\n")
	stage2 := strings.TrimRight(scanQuotes(stage1, false), "\n")
	if pgrepWait.Match(c.loc, stage2) {
		pattern, err := c.selfMatch(cmd, stage1)
		if err != nil {
			return guards.Decision{}, err
		}
		if pattern != "" {
			return guards.Refuse(pgrepMessage(pattern)), nil
		}
	}
	norm := strings.NewReplacer("\n", ";", "\r", ";").Replace(stage2)
	for _, seg := range strings.FieldsFunc(norm, separator) {
		seg = c.stripLead(seg)
		if seg == "" || wrapped.Match(c.loc, seg) || wrappedDirect.Match(c.loc, seg) {
			continue
		}
		if m := interpreted.Find(c.loc, seg); m != nil {
			return guards.Refuse(bareMessage(m[3])), nil
		}
		if m := direct.Find(c.loc, seg); m != nil {
			return guards.Refuse(bareMessage(m[1])), nil
		}
	}
	return guards.Decision{}, nil
}

func separator(r rune) bool { return strings.ContainsRune(";&|(){}`\n", r) }

func (c check) stripLead(s string) string {
	for {
		s = strings.TrimLeftFunc(s, c.loc.IsSpace)
		if keyword(s) {
			_, s, _ = strings.Cut(s, " ")
		} else {
			end := strings.IndexFunc(s, c.loc.IsSpace)
			if end < 0 {
				end = len(s)
			}
			if strings.Contains(s[:end], "=") {
				s = s[end:]
			} else {
				return s
			}
		}
	}
}

func keyword(s string) bool {
	word, _, found := strings.Cut(s, " ")
	if !found {
		return false
	}
	switch word {
	case "if", "then", "elif", "else", "while", "until", "do", "time", "env", "!":
		return true
	}
	return false
}

func (c check) invokesShell(line string) bool {
	found := false
	for _, seg := range strings.FieldsFunc(line, separator) {
		found = found || strings.Contains(seg, "<<")
		if found && shellFed.Match(c.loc, c.stripLead(seg)) {
			return true
		}
	}
	return false
}

func (c check) stripHeredocBodies(text string) string {
	var out, body strings.Builder
	delim := ""
	inside, dash, fed, literal := false, false, false, false
	for line := range strings.SplitSeq(text, "\n") {
		if inside {
			term := line
			if dash {
				term = strings.TrimLeft(term, "\t")
			}
			if term != delim {
				body.WriteString(line + "\n")
				continue
			}
			inside = false
			held := body.String()
			if fed || (!literal && (strings.Contains(held, "$(") || strings.Contains(held, "`"))) {
				out.WriteString(held)
			}
			out.WriteString(line + "\n")
			body.Reset()
			continue
		}
		out.WriteString(line + "\n")
		if !strings.Contains(line, "<<") || !heredocIntro.Match(c.loc, scanQuotes(line, true)) {
			continue
		}
		m := heredocIntro.Find(c.loc, line)
		if m == nil {
			continue
		}
		dash = m[2] == "-"
		switch {
		case m[4] != "":
			delim, literal = m[4], true
		case m[5] != "":
			delim, literal = m[5], true
		default:
			delim, literal = m[7], m[6] != ""
		}
		fed = c.invokesShell(line)
		inside = true
		body.Reset()
	}
	if inside {
		out.WriteString(body.String())
	}
	return out.String()
}

var neutral = strings.NewReplacer(";", " ", "&", " ", "|", " ", "(", " ", ")", " ", "{", " ", "}", " ", "`", " ", "\n", " ")

// scanQuotes blanks the quoted spans to find a here-document's opening, or drops
// the quotes and the separators inside them.
func scanQuotes(s string, detect bool) string {
	var out strings.Builder
	for i := 0; i < len(s); {
		switch s[i] {
		case '\'':
			n := strings.IndexByte(s[i+1:], '\'')
			if n < 0 {
				out.WriteString(s[i:])
				return out.String()
			}
			span := s[i+1 : i+1+n]
			if detect {
				out.WriteString("'" + strings.Repeat(" ", n) + "'")
			} else {
				out.WriteString(neutral.Replace(span))
			}
			i += n + 2
		case '"':
			j := i + 1
			closed := false
			for j < len(s) {
				n := strings.IndexAny(s[j:], `\"`)
				if n < 0 {
					break
				}
				j += n
				if s[j] == '"' {
					closed = true
					break
				}
				j += 2
			}
			if !closed {
				out.WriteString(s[i:])
				return out.String()
			}
			span := s[i+1 : j]
			switch {
			case detect:
				out.WriteString(`"` + strings.Repeat(" ", len(span)) + `"`)
			case strings.Contains(span, "$(") || strings.Contains(span, "`"):
				out.WriteString(`"` + span + `"`)
			default:
				out.WriteString(neutral.Replace(span))
			}
			i = j + 1
		default:
			n := strings.IndexAny(s[i:], `'"`)
			if n < 0 {
				n = len(s) - i
			}
			out.WriteString(s[i : i+n])
			i += n
		}
	}
	return out.String()
}

// selfMatch returns the pattern of a `pgrep -f` wait that the command itself holds.
func (c check) selfMatch(cmd, stage1 string) (string, error) {
	heads := stage1
	for {
		head := pgrepHead.Find(c.loc, heads)
		if head == nil {
			return "", nil
		}
		rest := head[0]
		_, heads, _ = strings.Cut(heads, rest)
		for {
			m := pgrepArg.Find(c.loc, rest)
			if m == nil {
				break
			}
			flags, pattern := m[1], m[4]+m[5]+m[6]
			_, rest, _ = strings.Cut(rest, m[0])
			if strings.Contains(flags, "x") || !strings.Contains(flags, "f") || pattern == "" {
				continue
			}
			if !plainPattern(pattern) || (!c.loc.UTF8 && !ascii(cmd)) {
				return "", guards.ErrNoAnswer
			}
			if shell.NewERE(pattern).Match(c.loc, cmd) {
				return pattern, nil
			}
		}
	}
}

func ascii(s string) bool {
	return strings.IndexFunc(s, func(r rune) bool { return r > 0x7f }) < 0
}

const (
	plainBytes  = " _-/:,=@%~#!<>'\";&0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
	setBytes    = "_./:-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
	escapeBytes = `.[]()*+?{}|^$\`
)

// plainPattern holds for the expressions that Go and the C library read alike:
// plain characters, `.`, simple bracket sets, escaped punctuation, and one
// repetition mark after any of these.
func plainPattern(p string) bool {
	atom := false
	for i := 0; i < len(p); i++ {
		switch ch := p[i]; {
		case ch == '*' || ch == '+' || ch == '?':
			if !atom {
				return false
			}
			atom = false
			continue
		case ch == '.' || strings.IndexByte(plainBytes, ch) >= 0:
		case ch == '\\':
			if i+1 == len(p) || strings.IndexByte(escapeBytes, p[i+1]) < 0 {
				return false
			}
			i++
		case ch == '[':
			n := strings.IndexByte(p[i+1:], ']')
			if n < 1 || strings.Trim(p[i+1:i+1+n], setBytes) != "" || !ranges(p[i+1:i+1+n]) {
				return false
			}
			i += n + 1
		default:
			return false
		}
		atom = true
	}
	return true
}

// ranges holds when every `-` in a bracket set is a literal end or a rising
// range between two digits or two letters of one case.
func ranges(set string) bool {
	if strings.HasPrefix(set, ":") || strings.HasPrefix(set, ".") {
		return false
	}
	for i := 1; i < len(set)-1; i++ {
		if set[i] != '-' {
			continue
		}
		lo, hi := set[i-1], set[i+1]
		if lo > hi || class(lo) == 0 || class(lo) != class(hi) {
			return false
		}
		i++
	}
	return true
}

func class(b byte) int {
	switch {
	case b >= '0' && b <= '9':
		return 1
	case b >= 'a' && b <= 'z':
		return 2
	case b >= 'A' && b <= 'Z':
		return 3
	}
	return 0
}

func pgrepMessage(pattern string) string {
	return "require-quiet-run: self-matching pgrep -f wait refused.\n\n" +
		"The pattern " + pattern + " occurs in this very command, and the shell running it\n" +
		"carries the command line, so pgrep -f always finds its own wrapper and\n" +
		"the loop never ends. Wait on something that cannot match itself:\n\n" +
		"  tail --pid=<pid> -f /dev/null     # or: wait <pid>\n" +
		"  the background task's own output file (until grep -q DONE <file>)\n" +
		"  a bracketed pattern: pgrep -f '[c]lear-cr-marker.sh'\n\n" +
		"Bypass: QUIET_RUN_BYPASS=1 <launching shell>; a per-call prefix does not work.\n"
}

func bareMessage(path string) string {
	label := "suite"
	if path == "scripts/ci/run-shell-tests.sh" {
		label = "shell-unit"
	}
	return "require-quiet-run: bare repo test-suite run refused.\n\n" +
		"scripts/quiet-run.sh already exists for this (docs/commands-catalog.md,\n" +
		"/quiet-run) - it runs the noisy suite, suppresses output, and prints ONE\n" +
		"OK/ERR line with the log path, instead of a hand-rolled background run\n" +
		"chased with tail/grep for the PASS/FAIL line. Run it wrapped;\n" +
		"only the literal labels \"suite\" and \"shell-unit\" are pre-approved, not a\n" +
		"derived name:\n\n" +
		"  bash scripts/quiet-run.sh " + label + " -- bash " + path + "\n\n" +
		"Append nothing to it: no > redirect, no 2>&1, no | pipe, no \"; echo rc\", no\n" +
		"timeout/env prefix. quiet-run keeps the full log and prints its path on a\n" +
		"failure; Read the log path for the failing assertion (RED-first included).\n\n" +
		"Bypass (streaming output genuinely needed): QUIET_RUN_BYPASS=1 <launching\n" +
		"shell>; a per-call prefix does not work.\n"
}
