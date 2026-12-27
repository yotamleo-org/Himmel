// Package banklift answers as scripts/hooks/block-bank-lift-writes.sh, only where
// that script cannot refuse; every other call gets no answer.
package banklift

import (
	"fmt"
	"os"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

var (
	pipedShell  = regexp.MustCompile(`(^|[^A-Za-z0-9_.-])(bash|sh|zsh|dash|ksh|rbash|mksh|ash)([^A-Za-z0-9_.-]|$)`)
	assignment  = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*\+?=`)
	bareHeredoc = regexp.MustCompile("<<-?[ \t]*[^ \t'\"\\\\<-]")
	interpreter = regexp.MustCompile(`^(python[0-9.]*|pypy[0-9.]*|perl[0-9.]*|ruby[0-9.]*|node|nodejs|deno|bun|php[0-9.]*|lua[0-9.]*|luajit|osascript|pwsh|powershell|rscript|julia|tclsh|wish|jshell|groovy|scala|kotlin|swift)$`)
	awk         = regexp.MustCompile(`^([gmn]?awk|busybox-awk)$`)
	unquote     = strings.NewReplacer("'", "", `"`, "", `\`, "")
)

var (
	skipped = []string{"{", "}", "!", "if", "then", "else", "elif", "do", "while", "until", "fi", "done", "coproc", "builtin", "nohup", "setsid", "unbuffer", "caffeinate"}
	unread  = []string{
		"function", "env", "sudo", "doas", "run0", "timeout", "nice", "ionice", "stdbuf", "command", "exec", "time", "eval", "source", ".",
		"bash", "sh", "zsh", "dash", "ksh", "mksh", "yash", "ash", "fish", "rbash", "dd", "cp", "mv", "install", "ln", "rsync", "gcp", "gmv", "gln", "ginstall",
	}
	writers = []string{"tee", "sponge", "touch", "truncate", "patch", "ex", "ed"}
)

type check struct {
	home, cwd, state string
}

// Check allows a call, or gives no answer.
func Check(in guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("block-bank-lift-writes: ", &d, &err)
	if why := doubt(in); why != "" {
		return guards.Decision{}, fmt.Errorf("%w: %s", guards.ErrNoAnswer, why)
	}
	return guards.Decision{}, nil
}

// doubt names what keeps the call from being allowed; empty allows it.
func doubt(in guards.Input) string {
	payload := string(in.Payload)
	if !utf8.ValidString(payload) || strings.ContainsRune(payload, 0) {
		return "input"
	}
	for _, tool := range []string{"jq", "awk"} {
		if _, err := guards.LookPath(in, tool); err != nil {
			return "input"
		}
	}
	docs, err := hookjson.Stream(payload)
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return "input"
	}
	tool, ok := text(docs[0], "tool_name")
	if !ok {
		return "input"
	}
	switch tool {
	case "Bash", "Write", "Edit", "MultiEdit", "NotebookEdit":
	case "apply_patch":
		return "patch"
	default:
		if strings.ContainsAny(tool, "\n\x00") {
			return "input"
		}
		return ""
	}
	home, ok := shell.Lookup(in.Env, "HOME")
	if !ok || !strings.HasPrefix(home, "/") {
		return "no-home"
	}
	cwd, ok := text(docs[0], "cwd")
	if !ok || cwd != "" && !strings.HasPrefix(cwd, "/") {
		return "input"
	}
	if cwd = strings.TrimRight(cwd, "\n"); cwd == "" {
		cwd = in.Dir
	}
	c := check{home: home, cwd: cwd, state: home + "/.himmel/state"}
	if same(cwd, c.state) {
		return "in-state-folder"
	}
	key := "command"
	if tool != "Bash" {
		key = "file_path"
		if v, ok := docs[0].Path("tool_input", key); ok && !v.Truthy() {
			key = "notebook_path"
		}
	}
	value, ok := text(docs[0], "tool_input", key)
	if !ok || strings.ContainsRune(value, 0) {
		return "input"
	}
	value = strings.TrimRight(value, "\n")
	if tool != "Bash" {
		if value != "" && !c.safe(value) {
			return "path"
		}
		return ""
	}
	return c.command(strings.ReplaceAll(value, "\r", ""))
}

func text(doc hookjson.Value, path ...string) (string, bool) {
	v, ok := doc.Path(path...)
	switch {
	case !ok:
		return "", false
	case !v.Truthy():
		return "", true
	}
	return v.Text, v.Kind == hookjson.String
}

func same(a, b string) bool {
	x, err := os.Stat(a)
	y, other := os.Stat(b)
	return err == nil && other == nil && os.SameFile(x, y)
}

// safe says that no spelling of this word can be the lift or its folder.
func (c check) safe(word string) bool {
	lower := strings.ToLower(word)
	for _, part := range []string{"lift", "usage", "state", ".himmel", "..", "*", "?", "[", "("} {
		if strings.Contains(lower, part) {
			return false
		}
	}
	path := word
	switch {
	case word == "~" || word == "$HOME" || word == "${HOME}":
		path = c.home
	case strings.HasPrefix(word, "~/"):
		path = c.home + word[1:]
	case strings.HasPrefix(word, "~"):
		path = "/home/" + word[1:]
	case strings.HasPrefix(word, "$HOME/"):
		path = c.home + word[5:]
	case strings.HasPrefix(word, "${HOME}/"):
		path = c.home + word[7:]
	}
	if !strings.HasPrefix(path, "/") {
		path = c.cwd + "/" + path
	}
	if strings.ContainsAny(path, "$`") {
		return !same(path[:strings.LastIndexByte(path, '/')+1], c.state)
	}
	info, err := os.Lstat(path)
	if err != nil {
		return true
	}
	return info.Mode()&os.ModeSymlink == 0 && !same(path, c.state) && !same(path, c.state+"/usage-lift.json")
}

func (c check) command(cmd string) string {
	if cmd == "" {
		return ""
	}
	if strings.ContainsFunc(cmd, func(r rune) bool { return r < ' ' && r != '\t' && r != '\n' }) {
		return "control-byte"
	}
	if strings.Contains(cmd, "$'") {
		return "ansi-c"
	}
	flat := strings.ToLower(unquote.Replace(strings.ReplaceAll(cmd, "\\\n", "")))
	if strings.Contains(flat, "usage") || strings.Contains(flat, "lift") {
		return "names-lift"
	}
	if strings.Contains(cmd, "|") && pipedShell.MatchString(cmd) {
		return "pipe-into-shell"
	}
	if bareHeredoc.MatchString(cmd) && (strings.Contains(cmd, "$(") || strings.Contains(cmd, "`")) {
		return "heredoc-substitution"
	}
	tokens, ok := shell.Tokenize(cmd)
	if !ok {
		return "untokenized"
	}
	words := tokens.Words
	for start, end := 0, 0; start < len(words); start = end {
		segment := words[start].Segment
		var args []string
		for end = start; end < len(words) && words[end].Segment == segment; end++ {
			switch w := words[end]; {
			case w.Redirect == "":
				args = append(args, w.Text)
			case !c.safe(w.Text):
				return "redirect"
			}
		}
		if why := c.clause(args); why != "" {
			return why
		}
		if segment > 0 && (tokens.Separators[segment-1] == ")" || tokens.Separators[segment-1] == "`") {
			for i := 1; i < len(args); i++ {
				if why := c.clause(args[i:]); why != "" {
					return why
				}
			}
		}
	}
	return ""
}

func base(word string) string {
	word = strings.TrimSuffix(word, "/")
	return strings.ToLower(word[strings.LastIndexByte(word, '/')+1:])
}

func (c check) clause(args []string) string {
	for len(args) > 0 && (slices.Contains(skipped, args[0]) || assignment.MatchString(args[0])) {
		args = args[1:]
	}
	if len(args) == 0 {
		return ""
	}
	word, args := args[0], args[1:]
	name := base(word)
	switch {
	case slices.Contains(unread, name) || interpreter.MatchString(name):
		return "command-" + name
	case name != "[" && name != "[[" && strings.ContainsAny(name, "*?[({"):
		return "pattern-command"
	case !c.outputs(args):
		return "output-option"
	case awk.MatchString(name):
		program := false
		for _, a := range args {
			if !program && !strings.HasPrefix(a, "-") {
				program = true
			} else if !c.safe(a) {
				return "awk-argument"
			}
		}
	case slices.Contains(writers, name):
		for _, a := range args {
			if !strings.HasPrefix(a, "-") && !c.safe(a) {
				return "writer"
			}
		}
	case name == "sed" || name == "gsed":
		return sed(args)
	}
	return ""
}

// outputs looks at what an -o or --output option is handed.
func (c check) outputs(args []string) bool {
	next := false
	for _, a := range args {
		if next && !c.safe(a) {
			return false
		}
		next = false
		option, value, joined := strings.Cut(a, "=")
		switch {
		case strings.HasPrefix(a, "--o"):
			long := option[2:]
			if strings.HasPrefix("output", long) || long == "output-document" || long == "out-file" || long == "outfile" {
				if !joined {
					next = true
				} else if !c.safe(value) {
					return false
				}
			}
		case len(a) > 1 && a[0] == '-' && a[1] != '-':
			if a[1] == 'o' || a[1] == 'O' {
				if len(a) == 2 {
					next = true
				} else if !c.safe(a[2:]) {
					return false
				}
			}
			if last := a[len(a)-1]; last == 'o' || last == 'O' {
				next = true
			}
		}
	}
	return true
}

// sed edits no file in place and writes none when no option edits and no
// script holds a w.
func sed(args []string) string {
	script, operand := false, false
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "-e":
			script = true
			if i++; i < len(args) && strings.ContainsAny(args[i], "wW") {
				return "sed"
			}
		case a == "-" || a == "-n" || a == "-E" || a == "-r" || a == "-s" || a == "-z" || a == "-u" || a == "-nE" || a == "-En" || a == "-nr" || a == "-rn":
		case len(a) > 1 && a[0] == '-':
			return "sed"
		case !script && !operand:
			operand = true
			if strings.ContainsAny(a, "wW") {
				return "sed"
			}
		}
	}
	return ""
}
