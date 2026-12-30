package shell

import (
	"fmt"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// maxLine is the longest command that is read; past it the programs are unknown.
const maxLine = 1 << 16

// Line is what one command line holds, read once for every check of an event.
// It is not the set of programs that can run: a program may start others and
// the line stays sure. A check must not read "not Unsure" as "no other program
// can run".
type Line struct {
	// Unsure, when not empty, says why what the shell itself starts is not known.
	// It speaks of nothing else.
	Unsure string
	// Open says that some word is not known: a variable, a substitution, a glob.
	// A here-document's text is no argument and does not make a line open.
	Open bool
	// Calls holds the simple commands, nested ones included. The export, declare,
	// local, readonly and let commands are not among them.
	Calls     []Simple
	Redirects []Redirect // every redirect; Here is not filled
	File      *syntax.File

	text   []string
	pieces map[string]bool
}

// Simple is one simple command. Its words have no Subs.
type Simple struct {
	Assigns []string
	Argv    []Word
}

// Mentions says whether any word holds name as a piece of its own, in any case.
// A piece ends at every byte but a letter, a digit and _ . + -.
func (l *Line) Mentions(name string) bool { return l.pieces[strings.ToLower(name)] }

// Contains says whether part is inside any literal text, in any case.
func (l *Line) Contains(part string) bool {
	part = strings.ToLower(part)
	return slices.ContainsFunc(l.text, func(s string) bool { return strings.Contains(s, part) })
}

// Programs that run text or a file which this reading does not follow.
var evaluators = map[string]bool{
	"sh": true, "bash": true, "zsh": true, "dash": true, "ksh": true, "ash": true, "fish": true,
	"pwsh": true, "powershell": true, "cmd": true, "eval": true, "source": true, "trap": true,
	"ssh": true, "su": true, "runuser": true, "watch": true, "script": true, "flock": true,
	"tmux": true, "screen": true, "xargs": true, "parallel": true,
	"python": true, "node": true, "bun": true, "deno": true, "perl": true, "ruby": true,
	"awk": true, "gawk": true, "mawk": true, "php": true, "lua": true, "osascript": true,
}

// Programs that run the program named among their words.
var wrappers = map[string]bool{
	"env": true, "sudo": true, "doas": true, "command": true, "builtin": true, "exec": true,
	"nohup": true, "nice": true, "timeout": true, "time": true, "stdbuf": true, "setsid": true,
	"ionice": true, "taskset": true, "chroot": true, "unshare": true, "nsenter": true,
}

var dequote = strings.NewReplacer(`"`, "", `'`, "", `\`, "")

// ReadLine reads a command. parse gives its syntax tree, which is not changed.
// home is HOME, and homeSet says that it is set.
func ReadLine(command string, parse func() (*syntax.File, error), home string, homeSet bool) (l *Line) {
	l = &Line{pieces: map[string]bool{}}
	defer func() {
		if r := recover(); r != nil {
			l.unsure(fmt.Sprintf("the command could not be read: %v", r))
		}
	}()
	switch {
	case len(command) > maxLine:
		l.unsure("the command is too long")
		return l
	case strings.ContainsAny(command, "\x00\r"):
		l.unsure("the command holds a NUL or a carriage return")
		return l
	}
	file, err := parse()
	if err != nil {
		l.unsure("the command does not parse")
		return l
	}
	m := model{Env: Env{Home: home, HomeTaint: !homeSet}}
	if err := m.inspect(file); err != nil {
		l.unsure(err.Error())
		return l
	}
	l.File = file
	heredocs := map[*syntax.Word]bool{}
	for node := range syntax.Preorder(file) {
		switch n := node.(type) {
		case *syntax.Lit:
			l.add(n.Value)
		case *syntax.SglQuoted:
			l.add(n.Value)
		case *syntax.Redirect:
			d := Redirect{Op: n.Op.String()}
			if n.N != nil {
				d.FD = &n.N.Value
			}
			if n.Word != nil {
				d.Word = m.bare(n.Word)
			}
			if n.Hdoc != nil {
				heredocs[n.Hdoc] = true
			}
			l.Redirects = append(l.Redirects, d)
		case *syntax.Word:
			w := m.bare(n)
			for _, v := range w.Values {
				l.add(v.Text)
			}
			if !heredocs[n] && !known(*w) {
				l.Open = true
			}
		case *syntax.CallExpr:
			l.call(m, n)
		}
	}
	return l
}

func (l *Line) unsure(why string) {
	if l.Unsure == "" {
		l.Unsure = why
	}
}

func (l *Line) add(s string) {
	for _, form := range []string{s, dequote.Replace(s)} {
		form = strings.ToLower(form)
		l.text = append(l.text, form)
		for _, p := range strings.FieldsFunc(form, between) {
			l.pieces[p] = true
		}
	}
}

func between(c rune) bool {
	return (c < 'a' || c > 'z') && (c < '0' || c > '9') && !strings.ContainsRune("_.+-", c)
}

// known says that the word is literal and no glob; [ and [[ alone are no glob.
func known(w Word) bool {
	return w.Type == "lit" && !slices.ContainsFunc(w.Values, func(v Value) bool {
		return v.Glob && v.Text != "[" && v.Text != "[["
	})
}

func (l *Line) call(m model, n *syntax.CallExpr) {
	c := Simple{}
	for _, a := range n.Assigns {
		if a.Name != nil {
			c.Assigns = append(c.Assigns, a.Name.Value)
		}
	}
	open, wraps, finds, runs, split, env, dot := false, false, false, false, false, false, false
	for i, a := range n.Args {
		w := *m.bare(a)
		c.Argv = append(c.Argv, w)
		if !known(w) {
			open = true
			if i == 0 {
				l.unsure("a program word is not literal")
			}
		}
		for _, v := range w.Values {
			text := strings.ToLower(v.Text)
			base := text[strings.LastIndexByte(text, '/')+1:]
			if evaluators[base] || evaluators[strings.TrimRight(base, "0123456789.")] {
				l.unsure(base + " runs what this reading does not follow")
			}
			if i == 0 && base == "." {
				l.unsure(". runs a file")
			}
			wraps = wraps || wrappers[base]
			finds = finds || base == "find"
			env = env || base == "env"
			runs = runs || text == "-exec" || text == "-execdir" || text == "-ok" || text == "-okdir"
			split = split || strings.HasPrefix(text, "--s") ||
				strings.HasPrefix(text, "-") && !strings.HasPrefix(text, "--") && strings.Contains(text, "s")
			dot = dot || text == "."
		}
	}
	switch {
	case wraps && open:
		l.unsure("a wrapper has a word that is not literal")
	case wraps && dot:
		l.unsure("a wrapper may run a file with .")
	case env && split:
		l.unsure("env may split a string into a command")
	case finds && runs && open:
		l.unsure("find -exec has a word that is not literal")
	}
	l.Calls = append(l.Calls, c)
}
