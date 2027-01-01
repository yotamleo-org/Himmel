// Package unwrap answers for commands wrapped in other commands, as
// scripts/hooks/lib/guard-unwrap.sh does.
package unwrap

import (
	"fmt"
	"strconv"
	"strings"

	"himmel/core/internal/shell"
)

const (
	MaxDepth    = 8
	MaxVariants = 32
	Shells      = " bash sh zsh dash ksh mksh ash yash posh "
)

var (
	nested = shell.NewERE(`(^|[^A-Za-z0-9_.-])(ba|z|da|k|mk|a|ya|po)?sh(\.exe)?["']?[[:space:]]+([-+][A-Za-z]*[[:space:]]+)*["']?[-+][A-Za-z]*c`)
	evals  = shell.NewERE("(^|[;&|(`[:space:]])eval[[:space:]]")
	split  = shell.NewERE("(^|[;&|(`]|\\$\\()[[:space:]]*[A-Za-z0-9_./-]*[A-Za-z0-9_./-][\"'\\][^[:space:]]*")
	moves  = shell.NewERE(`(^|[^A-Za-z0-9_-])(cd|pushd|popd)[[:space:]]|(^|[^A-Za-z0-9_-])env[[:space:]].*(-C|--chdir)`)
	braced = shell.NewERE(`\$\{[^}]*\}`)
	opener = shell.NewERE(`(^|[^<])<<(-?)[[:space:]]*("[A-Za-z_][A-Za-z0-9_]*"|'[A-Za-z_][A-Za-z0-9_]*'|[A-Za-z_][A-Za-z0-9_]*)`)
)

var shortValues = map[string]string{
	"env": "uCS", "exec": "a", "nice": "n", "ionice": "cnp", "timeout": "sk",
	"time": "fo", "stdbuf": "ioe", "sudo": "ughpCDrtUT", "doas": "uC", "xargs": "InLPsdEa",
}

var longValues = map[string]bool{
	"env:--unset": true, "env:--chdir": true, "env:--split-string": true,
	"nice:--adjustment": true, "ionice:--class": true, "ionice:--classdata": true, "ionice:--pid": true,
	"timeout:--signal": true, "timeout:--kill-after": true, "time:--format": true, "time:--output": true,
	"stdbuf:--input": true, "stdbuf:--output": true, "stdbuf:--error": true,
	"sudo:--user": true, "sudo:--group": true, "sudo:--host": true, "sudo:--prompt": true, "sudo:--chdir": true,
	"sudo:--role": true, "sudo:--type": true, "sudo:--other-user": true, "sudo:--close-from": true,
	"sudo:--command-timeout": true,
	"xargs:--arg-file":       true, "xargs:--max-args": true, "xargs:--max-procs": true, "xargs:--max-chars": true,
	"xargs:--delimiter": true, "xargs:--eof": true, "xargs:--max-lines": true,
}

const (
	optionOnly = -1
	subcommand = -2
	actionList = -3
)

type starter struct {
	operands    int
	raw         bool
	short       string
	carry, long string
}

var starters = map[string]starter{
	"find":                  {operands: actionList, carry: " -exec -execdir -ok -okdir "},
	"fd":                    {operands: actionList, short: "dEetScjoC", carry: " -x -X --exec --exec-batch "},
	"flock":                 {operands: 1, short: "wE", carry: " c --command ", long: " --timeout --wait --conflict-exit-code "},
	"taskset":               {operands: 1},
	"systemd-run":           {short: "pEuMH", long: " --property --setenv --unit --uid --gid --nice --working-directory --slice --description --machine --host --service-type --on-active --on-calendar "},
	"watch":                 {raw: true, short: "nqs", long: " --interval --equexit --shotsdir "},
	"parallel":              {raw: true, short: "jINnPSLsCaE", long: " --jobs --delay --timeout --retries --joblog --results --tmpdir --workdir --max-args --max-procs --arg-file --colsep --sshlogin --sshloginfile --tagstring --halt --load --memfree --nice --block --env "},
	"ssh":                   {operands: 1, short: "BbcDEeFIiJLlmOpPQRSWw", carry: " o "},
	"script":                {operands: 1, short: "EIOBTmo", carry: " c --command ", long: " --echo --log-in --log-out --log-io --log-timing --logging-format --output-limit "},
	"su":                    {operands: optionOnly, short: "gGswu", carry: " c --command --session-command "},
	"rsync":                 {operands: optionOnly, short: "fBMT", carry: " e --rsh --rsync-path "},
	"tar":                   {operands: optionOnly, short: "fCTXbgHKLNVF", carry: " I --use-compress-program --to-command --checkpoint-action "},
	"git":                   {operands: subcommand, short: "C", carry: " c ", long: " --git-dir --work-tree --namespace --config-env "},
	"git bisect":            {operands: subcommand},
	"git submodule":         {operands: subcommand},
	"git bisect run":        {},
	"git submodule foreach": {raw: true},
	"git rebase":            {operands: optionOnly, short: "sX", carry: " x --exec "},
	"git fetch":             {operands: optionOnly, carry: " --upload-pack --receive-pack --exec "},
}

func starterFor(name string) (starter, bool) {
	switch name {
	case "gfind", "bfs":
		name = "find"
	case "fdfind":
		name = "fd"
	case "gtar":
		name = "tar"
	case "git clone", "git pull", "git push", "git ls-remote", "git archive":
		name = "git fetch"
	}
	s, ok := starters[name]
	return s, ok
}

const unreadable = `guard-unwrap: refusing a command whose quoting this guard cannot read and that runs a nested shell, an eval or a quoted command word.
`

const unreadableHelp = `    Cause: this guard's tokenizer could not read the command as written: a backtick inside double quotes (it opens a command substitution; a Markdown fence such as ` + "```" + `bash in a "…" grep pattern is the usual case), an unterminated quote or heredoc (bash -n fails), a case arm ending in ;;, or more than 8 KiB.
    Retry: put a pattern that holds a backtick or a quote in single quotes, or write it to a file with the Write tool and pass the file (grep -f <file>); split a case statement or a long command into separate calls; edit a file with the Edit tool.
    Single-run bypass: the operator runs the command once in their own terminal, where no hook runs; no launch switch skips this check in every hook that runs it.
`

type Settings struct {
	Depth      int
	CwdUnknown bool
	KeepXargs  bool
	NoSkip     bool
	Quiet      bool
	QuoteArgs  bool
}

func SettingsFrom(env []string) Settings {
	get := func(name string) string {
		v, _ := shell.Lookup(env, name)
		return v
	}
	s := Settings{
		CwdUnknown: get("GUARD_UNWRAP_CWD") == "unknown",
		KeepXargs:  get("GUARD_UNWRAP_XKEPT") == "1",
		NoSkip:     get("GUARD_UNWRAP_NOSKIP") == "1",
		QuoteArgs:  get("GU_QUOTE_ARGS") == "1",
	}
	if v := get("GUARD_EXPANSION_DEPTH"); v != "" && v != "0" {
		s.Quiet = true
	}
	if depth := get("GUARD_UNWRAP_DEPTH"); depth != "" {
		n, err := strconv.ParseUint(depth, 10, 31)
		s.Depth = int(n)
		if err != nil {
			s.Depth = MaxDepth
		}
	}
	return s
}

type Child func(command string, s Settings) (refused bool, message string)

type Result struct {
	Refused    bool
	Message    string
	CwdUnknown bool

	// Tokenized says that the command could be split. Segments then holds, for
	// each of its segments that runs something, the words from the command word on.
	Tokenized bool
	Segments  [][]string
}

func Flatten(l shell.Locale, s string) string {
	var out strings.Builder
	for {
		m := braced.Find(l, s)
		if m == nil {
			return out.String() + s
		}
		before, after, _ := strings.Cut(s, m[0])
		out.WriteString(before + "${GU}")
		s = after
	}
}

func StripHeredocs(l shell.Locale, s string) string {
	var out strings.Builder
	var pending []string
	for line := range strings.SplitSeq(s, "\n") {
		if len(pending) > 0 {
			t := line
			delim, tabs := strings.CutPrefix(pending[0], "-")
			if tabs {
				t = strings.TrimLeft(line, "\t")
			}
			if t == delim {
				out.WriteString(line + "\n")
				pending = pending[1:]
			}
			continue
		}
		out.WriteString(line + "\n")
		for rest := line; ; {
			m := opener.Find(l, rest)
			if m == nil {
				break
			}
			d := strings.NewReplacer(`"`, "", "'", "").Replace(m[3])
			if m[2] != "" {
				d = "-" + d
			}
			pending = append(pending, d)
			_, rest, _ = strings.Cut(rest, m[0])
		}
	}
	return strings.TrimSuffix(out.String(), "\n")
}

type segment struct {
	words, redirects []int
	core, xargs      int
	lookup           bool
}

type state struct {
	shell.Tokens
	set            Settings
	locale         shell.Locale
	segments       []segment
	bodies, splits []string
	started, raw   []string
	shift, strip   bool
	fromAnywhere   bool
}

func base(s string) string { return s[strings.LastIndexByte(s, '/')+1:] }

func Run(l shell.Locale, cmd string, set Settings, child Child) Result {
	if set.Depth == 0 {
		set.KeepXargs = false
	}
	res := Result{CwdUnknown: set.CwdUnknown}
	tokens, ok := shell.Tokenize(cmd)
	if !ok {
		flat := Flatten(l, cmd)
		plain := StripHeredocs(l, flat)
		if flat != cmd {
			tokens, ok = shell.Tokenize(flat)
		}
		if !ok && plain != flat {
			tokens, ok = shell.Tokenize(plain)
		}
		if !ok {
			if nested.Match(l, plain) || evals.Match(l, plain) || split.Match(l, plain) {
				res.Refused, res.Message = true, unreadable
				if !set.Quiet {
					res.Message += unreadableHelp
				}
			} else if moves.Match(l, plain) {
				res.CwdUnknown = true
			}
			return res
		}
	}
	st := &state{Tokens: tokens, set: set, locale: l, fromAnywhere: true}
	if set.Depth == 0 && !set.NoSkip && !strings.ContainsAny(cmd, "$`();&|<>\n") {
		st.fromAnywhere = false
	}
	st.segments = make([]segment, len(tokens.Separators))
	for k := range tokens.Words {
		s := &st.segments[tokens.Words[k].Segment]
		if tokens.Words[k].Redirect == "" {
			s.words = append(s.words, k)
		} else {
			s.redirects = append(s.redirects, k)
		}
	}
	for i := range st.segments {
		st.segments[i].xargs = -1
		st.findCore(&st.segments[i])
		st.shellBodies(&st.segments[i])
		st.startedCommands(&st.segments[i])
	}
	if st.shift {
		res.CwdUnknown = true
	}
	res.Tokenized = true
	for _, s := range st.segments {
		if s.lookup || s.core >= len(s.words) {
			continue
		}
		words := make([]string, 0, len(s.words)-s.core)
		for _, k := range s.words[s.core:] {
			words = append(words, st.Words[k].Text)
		}
		res.Segments = append(res.Segments, words)
	}
	st.runChildren(cmd, child, &res)
	return res
}

func (st *state) value(wrap, option, v string) {
	switch wrap + ":" + option {
	case "env:C", "env:--chdir", "sudo:D", "sudo:--chdir":
		st.shift = true
	case "env:S", "env:--split-string":
		st.bodies = append(st.bodies, v)
		st.splits = append(st.splits, v)
	}
}

func (st *state) envAssignment(w string) bool {
	first := []rune(w[:min(len(w), 4)])
	return len(first) > 0 && strings.Contains(w[1:], "=") &&
		(first[0] == '_' || st.locale.IsLower(first[0]) || st.locale.IsUpper(first[0]))
}

func (st *state) findCore(s *segment) {
	wrap, pending := "", ""
	ended, duration := false, false
	p := 0
loop:
	for ; p < len(s.words); p++ {
		tok := st.Words[s.words[p]]
		w := tok.Text
		if pending != "" {
			st.value(wrap, pending, w)
			pending = ""
			continue
		}
		if (tok.Assignment && (wrap == "" || wrap == "env")) || (wrap == "env" && st.envAssignment(w)) {
			st.strip = true
			continue
		}
		if wrap != "" && !ended {
			switch {
			case w == "--":
				ended = true
				continue
			case strings.HasPrefix(w, "--"):
				if option, v, ok := strings.Cut(w, "="); ok {
					st.value(wrap, option, v)
				} else if longValues[wrap+":"+w] {
					pending = w
				}
				continue
			case len(w) > 1 && w[0] == '-':
				if wrap == "command" && strings.ContainsAny(w, "vV") {
					s.lookup = true
					s.core = len(s.words)
					return
				}
				for j := 1; j < len(w); j++ {
					if strings.IndexByte(shortValues[wrap], w[j]) < 0 {
						continue
					}
					if j+1 < len(w) {
						st.value(wrap, w[j:j+1], w[j+1:])
					} else {
						pending = w[j:]
					}
					break
				}
				continue
			}
		}
		if duration {
			duration = false
			continue
		}
		switch b := base(w); b {
		case "env", "command", "builtin", "exec", "nohup", "setsid", "nice", "ionice", "timeout", "time", "stdbuf", "sudo", "doas", "xargs":
			wrap, ended, duration = b, false, b == "timeout"
			if b == "xargs" && s.xargs < 0 {
				s.xargs = p
			}
			st.strip = true
		case "!", "{", "if", "then", "else", "elif", "while", "until", "do":
			wrap, ended, duration = "", false, false
			st.strip = true
		case "cd", "pushd", "popd":
			st.shift = true
			break loop
		default:
			break loop
		}
	}
	s.core = p
}

func (st *state) shellBodies(s *segment) {
	n := len(s.words)
	if n > 0 && s.core == 0 && !st.fromAnywhere {
		switch st.Words[s.words[0]].Text {
		case "echo", "printf", ":", "true", "false", "test", "[":
			return
		}
	}
	for j := range n {
		b := strings.TrimSuffix(base(st.Words[s.words[j]].Text), ".exe")
		if !strings.Contains(Shells, " "+b+" ") {
			continue
		}
		found := false
		q := j + 1
	options:
		for q < n {
			w := st.Words[s.words[q]].Text
			switch {
			case w == "--":
				q++
				break options
			case w == "--rcfile" || w == "--init-file":
				q += 2
			case strings.HasPrefix(w, "--"):
				q++
			case len(w) > 1 && (w[0] == '-' || w[0] == '+'):
				found = found || strings.Contains(w[1:], "c")
				q += 1 + strings.Count(w[1:], "o") + strings.Count(w[1:], "O")
			default:
				break options
			}
		}
		if found && q < n {
			st.bodies = append(st.bodies, st.Words[s.words[q]].Text)
		}
	}
}

func (st *state) startedBy(how starter, name, option, v string) {
	if !strings.Contains(how.carry, " "+option+" ") {
		return
	}
	key, setting, assigned := strings.Cut(v, "=")
	switch {
	case name == "git" && option == "c":
		if !assigned {
			return
		}
		switch {
		case strings.HasPrefix(key, "alias."):
			if command, bang := strings.CutPrefix(setting, "!"); bang {
				setting = command
			} else if setting != "" {
				setting = "git " + setting
			}
		case strings.HasPrefix(key, "pager."):
		default:
			switch key {
			case "core.sshCommand", "core.sshcommand", "core.pager", "core.editor", "core.fsmonitor", "sequence.editor", "diff.external":
			default:
				return
			}
		}
		v = setting
	case name == "ssh" && option == "o":
		at := strings.IndexAny(v, "= ")
		if at < 0 {
			return
		}
		switch v[:at] {
		case "ProxyCommand", "proxycommand", "LocalCommand", "localcommand":
			v = v[at+1:]
		default:
			return
		}
	case (name == "tar" || name == "gtar") && option == "--checkpoint-action":
		if key != "exec" || !assigned {
			return
		}
		v = setting
	}
	if v != "" {
		st.raw = append(st.raw, v)
	}
}

func (st *state) startedWord(k int, raw bool) string {
	tok := st.Words[k]
	switch {
	case tok.Text == "{}":
		return "'{}'"
	case raw:
		return tok.Text
	case st.set.QuoteArgs && tok.Quoted:
		return quoted(tok.Text)
	}
	text, _ := render(tok)
	return text
}

func (st *state) startedCommands(s *segment) {
	if s.core >= len(s.words) {
		return
	}
	name := base(st.Words[s.words[s.core]].Text)
	how, ok := starterFor(name)
	if !ok {
		return
	}
	words := s.words[s.core+1:]
	if how.operands == actionList {
		st.startedActions(how, words)
		return
	}
	pending, ended := "", false
	for p, k := range words {
		w := st.Words[k].Text
		if pending != "" {
			st.startedBy(how, name, pending, w)
			pending = ""
			continue
		}
		if !ended {
			switch {
			case w == "--":
				ended = true
				continue
			case strings.HasPrefix(w, "--"):
				if option, v, ok := strings.Cut(w, "="); ok {
					st.startedBy(how, name, option, v)
				} else if strings.Contains(how.carry+how.long, " "+w+" ") {
					pending = w
				}
				continue
			case len(w) > 1 && w[0] == '-':
				for j := 1; j < len(w); j++ {
					option := w[j : j+1]
					if !strings.Contains(how.carry, " "+option+" ") && !strings.Contains(how.short, option) {
						continue
					}
					if j+1 < len(w) {
						st.startedBy(how, name, option, w[j+1:])
					} else {
						pending = option
					}
					break
				}
				continue
			}
		}
		switch {
		case how.operands == optionOnly:
			continue
		case how.operands == subcommand:
			name += " " + w
			if how, ok = starterFor(name); !ok {
				return
			}
			ended = false
			continue
		case how.operands > 0:
			how.operands--
			continue
		case name == "ssh":
			return
		}
		var parts []string
		for _, k := range words[p:] {
			parts = append(parts, st.startedWord(k, how.raw))
		}
		text := join(parts)
		switch {
		case text == "":
		case how.raw:
			st.raw = append(st.raw, text)
		default:
			st.started = append(st.started, text)
		}
		return
	}
}

func (how starter) action(w string) (option, v string) {
	switch {
	case how.short == "":
	case strings.HasPrefix(w, "--"):
		option, v, _ = strings.Cut(w, "=")
		return option, v
	case len(w) > 1 && w[0] == '-':
		for j := 1; j < len(w); j++ {
			option = "-" + w[j:j+1]
			if strings.Contains(how.carry, " "+option+" ") {
				return option, w[j+1:]
			}
			if strings.Contains(how.short, w[j:j+1]) {
				break
			}
		}
		return option, ""
	}
	return w, ""
}

func (st *state) startedActions(how starter, words []int) {
	text, previous, open, attached := "", "", false, false
	flush := func() {
		if text != "" {
			st.started = append(st.started, text)
		}
		text, open, attached = "", false, false
	}
	for _, k := range words {
		w := st.Words[k].Text
		option, v := "", ""
		if text == "" || attached {
			option, v = how.action(w)
		}
		if strings.Contains(how.carry, " "+option+" ") {
			flush()
			open = true
			if v != "" {
				text, attached = quoted(v), true
			}
		} else if open {
			if w == ";" || (previous == "{}" && w == "+") {
				flush()
			} else {
				text = join([]string{text, st.startedWord(k, false)})
			}
		}
		previous = w
	}
	flush()
}

func only(s, extra string) bool {
	if s == "" {
		return false
	}
	for i := range len(s) {
		c := s[i]
		if (c < '0' || c > '9') && (c|0x20 < 'a' || c|0x20 > 'z') && strings.IndexByte(extra, c) < 0 {
			return false
		}
	}
	return true
}

func render(tok shell.Token) (text string, bare bool) {
	w := tok.Text
	if only(w, "_./:@%+,=~^-") ||
		(tok.Globs && only(w, "][_./:@%+,=~^*?{}!-")) ||
		(tok.Expands && only(w, "_./:@%+,=~^${}-")) {
		return w, true
	}
	return quoted(w), false
}

func quoted(w string) string { return "'" + strings.ReplaceAll(w, "'", `'\''`) + "'" }

func (st *state) renderSegment(s *segment, cmd string) (seg, withXargs string, trigger bool) {
	var parts, before []string
	if !s.lookup {
		if s.core < len(s.words) && base(st.Words[s.words[s.core]].Text) == "eval" {
			body := ""
			for _, k := range s.words[s.core+1:] {
				if body != "" {
					body += " "
				}
				body += st.Words[k].Text
			}
			if body != "" {
				st.bodies = append(st.bodies, body)
			}
		}
		for at := s.core; at < len(s.words); at++ {
			tok := st.Words[s.words[at]]
			text, bare := render(tok)
			if st.set.QuoteArgs && at != s.core && tok.Quoted {
				text = quoted(tok.Text)
				trigger = trigger || (!tok.Expands && !strings.Contains(cmd, text) && !strings.Contains(cmd, `"`+tok.Text+`"`))
			} else if bare && tok.Quoted && !tok.Expands {
				trigger = true
			}
			parts = append(parts, text)
		}
		if s.xargs >= 0 {
			for at := s.xargs; at < s.core; at++ {
				text, _ := render(st.Words[s.words[at]])
				before = append(before, text)
			}
		}
	}
	seg = join(parts)
	withXargs = join(before)
	if withXargs != "" && seg != "" {
		withXargs += " "
	}
	withXargs += seg
	for _, k := range s.redirects {
		tok := st.Words[k]
		if shell.HeredocOperator(tok.Redirect) {
			continue
		}
		text, _ := render(tok)
		seg = join([]string{seg, tok.Redirect + text})
		withXargs = join([]string{withXargs, tok.Redirect + text})
	}
	return seg, withXargs, trigger
}

func join(parts []string) string {
	out := ""
	for _, p := range parts {
		if out != "" {
			out += " "
		}
		out += p
	}
	return out
}

func (st *state) variants(cmd string) (commands []string, trigger bool) {
	rendered, withXargs := "", ""
	for i := range st.segments {
		seg, xseg, t := st.renderSegment(&st.segments[i], cmd)
		trigger = trigger || t
		if seg == "" {
			continue
		}
		sep := st.Separators[i]
		switch sep {
		case "", "&&", "||", "|", "|&", "&":
		default:
			sep = ";"
		}
		if sep != "" {
			sep = " " + sep + " "
		}
		rendered += seg + sep
		withXargs += xseg + sep
	}
	if st.strip {
		trigger = true
		st.set.NoSkip = true
	}
	if strings.Contains(cmd, "\\\n") {
		trigger = true
	}
	if len(st.bodies) > MaxVariants {
		return nil, false
	}
	if !trigger {
		child := ""
		for _, b := range st.bodies {
			if child != "" {
				child += "\n"
			}
			child += b
		}
		return []string{child, strings.Join(st.started, "\n"), strings.Join(st.raw, "\n")}, false
	}
	tail := ""
	for _, s := range st.splits {
		tail += "\n" + s
	}
	out := []string{rendered + tail}
	if withXargs != rendered {
		out = append(out, withXargs+tail)
	}
	return out, true
}

func (st *state) runChildren(cmd string, child Child, res *Result) {
	variants, rendered := st.variants(cmd)
	if variants == nil {
		res.Refused = true
		res.Message = fmt.Sprintf("guard-unwrap: refusing a command with more than %d nested shell bodies.\n", MaxVariants)
		return
	}
	if st.set.KeepXargs {
		return
	}
	for i, v := range variants {
		if v == "" || v == cmd {
			continue
		}
		if st.set.Depth >= MaxDepth {
			res.Refused = true
			res.Message = fmt.Sprintf("guard-unwrap: refusing a command nested more than %d levels deep.\n", MaxDepth)
			return
		}
		next := st.set
		next.Depth++
		next.CwdUnknown = res.CwdUnknown
		next.KeepXargs = rendered && i > 0
		refused, message := child(v, next)
		if !refused {
			continue
		}
		res.Refused = true
		if message = strings.TrimRight(message, "\n"); message != "" {
			res.Message = message + "\n"
		}
		if st.set.Depth == 0 {
			res.Message += "    (denied in the form the shell actually runs: quotes removed, wrappers stripped, nested shell bodies read; rc=2)\n"
		}
		return
	}
}
