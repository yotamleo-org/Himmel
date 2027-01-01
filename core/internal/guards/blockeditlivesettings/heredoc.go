package blockeditlivesettings

import (
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"himmel/core/internal/shell"
)

/** catCommands collects the commands of a list. outer: without those inside a substitution. */
type catCommands struct {
	calls []*shell.Statement
	outer bool
}

func (g *guard) withoutBodies() {
	if !strings.Contains(g.cmd, "<<") || strings.Contains(g.cmd, "\\\n") {
		return
	}
	if !g.has("shfmt") {
		g.noParser = true
		return
	}
	file, err := shell.Parse(strings.NewReader(g.cmd))
	if err != nil || !bodiesClosed(g.cmd) {
		return
	}
	list, err := shell.Model(file, shell.Env{Home: g.home})
	if err != nil {
		return
	}
	var c catCommands
	known := c.all(list)
	note, written := g.savedNote(c.calls)
	if known && note && !written {
		g.openTarget = true
		return
	}
	if !known || !note && (g.match(bareHeredocRE, g.cmd) || !g.commitMessage(c.calls)) {
		o := catCommands{outer: true}
		if o.all(list) {
			note, written = g.savedNote(o.calls)
			g.openTarget = note && !written
		}
		return
	}
	if text := chomp(joinedCalls(c.calls)); text != "" {
		g.cmd = text
	}
}

const afterBodies = "__after_the_bodies__"

func bodiesClosed(cmd string) bool {
	file, err := shell.Parse(strings.NewReader(cmd + "\n" + afterBodies))
	if err != nil || len(file.Stmts) == 0 {
		return false
	}
	last, ok := file.Stmts[len(file.Stmts)-1].Cmd.(*syntax.CallExpr)
	return ok && len(last.Args) == 1 && last.Args[0].Lit() == afterBodies
}

func (c *catCommands) all(list []shell.Statement) bool {
	for _, s := range list {
		if !c.one(&s) {
			return false
		}
	}
	return true
}

func (c *catCommands) inWords(list []shell.Word) bool {
	if c.outer {
		return true
	}
	for _, w := range list {
		for _, sub := range w.Subs {
			if !c.all(sub) {
				return false
			}
		}
	}
	return true
}

func (c *catCommands) one(s *shell.Statement) bool {
	if s.Cmd == nil {
		return false
	}
	switch s.Cmd.Kind {
	case "call":
		return c.call(s)
	case "and", "or", "pipe":
		return c.one(s.Cmd.X) && c.one(s.Cmd.Y)
	case "sub", "block", "wrap":
		return len(s.Redirs) == 0 && c.all(s.Cmd.Body)
	case "compound":
		if len(s.Redirs) != 0 || !c.inWords(s.Cmd.Words) {
			return false
		}
		for _, body := range s.Cmd.Bodies {
			if !c.all(body) {
				return false
			}
		}
		return true
	}
	return false
}

func (c *catCommands) call(s *shell.Statement) bool {
	argv := s.Cmd.Argv
	if len(s.Cmd.Assigns) != 0 || len(argv) == 0 || argv[0].Type != "lit" || !c.inWords(argv) {
		return false
	}
	for _, r := range s.Redirs {
		if r.Word != nil && !c.inWords([]shell.Word{*r.Word}) {
			return false
		}
	}
	c.calls = append(c.calls, s)
	return true
}

func joinedCalls(calls []*shell.Statement) string {
	var parts []string
	for _, s := range calls {
		var text []string
		for _, w := range s.Cmd.Argv {
			n := 1
			if w.Type == "lit" {
				n = len(w.Values)
			}
			for range n {
				text = append(text, w.Raw)
			}
		}
		for _, r := range s.Redirs {
			if r.Here != nil || r.Word == nil {
				continue
			}
			fd := ""
			if r.FD != nil {
				fd = *r.FD
			}
			text = append(text, fd+r.Op+" "+r.Word.Raw)
		}
		parts = append(parts, strings.Join(text, " "))
	}
	return strings.Join(parts, " ; ")
}

func plainBody(r shell.Redirect) bool {
	return r.Here != nil && r.Here.Text != nil && !strings.Contains(*r.Here.Text, `\`)
}

func hasHeredoc(s *shell.Statement) bool {
	return slices.ContainsFunc(s.Redirs, func(r shell.Redirect) bool { return r.Here != nil })
}

func (g *guard) writtenOut(w shell.Word) bool {
	return w.Type == "lit" && !slices.ContainsFunc(w.Values, func(v shell.Value) bool { return v.Glob || g.match(devicePathRE, v.Text) })
}

/** teeTarget: also a tee word that the parser doubts only because the note's own text names HOME or PWD; cat and tee set neither. */
func (g *guard) teeTarget(w shell.Word) bool {
	return g.writtenOut(w) || w.Type == "amb" && g.match(homeTargetRE, w.Raw)
}

/** savedNote: every command is cat or tee, and one at least reads a heredoc. written: each target is written out. */
func (g *guard) savedNote(calls []*shell.Statement) (note, written bool) {
	written = true
	for _, s := range calls {
		if !oneOf(s.Cmd.Argv[0].Raw, "cat", "tee") {
			return false, false
		}
		if s.Cmd.Argv[0].Raw == "tee" && slices.ContainsFunc(s.Cmd.Argv, func(w shell.Word) bool { return !g.teeTarget(w) }) {
			written = false
		}
		for _, r := range s.Redirs {
			if r.Here != nil {
				if !plainBody(r) {
					return false, false
				}
				continue
			}
			if r.Op != ">" && r.Op != ">>" {
				return false, false
			}
			if r.Word == nil || len(r.Word.Values) != 1 || !g.writtenOut(*r.Word) {
				written = false
			}
		}
	}
	return slices.ContainsFunc(calls, hasHeredoc), written
}

type argument struct {
	text      string
	lit, glob bool
}

func arguments(s *shell.Statement) []argument {
	var out []argument
	for _, w := range s.Cmd.Argv {
		if w.Type != "lit" {
			out = append(out, argument{})
			continue
		}
		for _, v := range w.Values {
			out = append(out, argument{v.Text, true, v.Glob})
		}
	}
	return out
}

func gitSubcommand(s *shell.Statement) string {
	argv := s.Cmd.Argv
	if len(argv) < 2 || argv[0].Raw != "git" || slices.ContainsFunc(arguments(s), func(a argument) bool { return !a.lit || a.glob }) {
		return ""
	}
	return argv[1].Raw
}

/** readsMessage: s is a git commit that takes its message from file, with no second such option. */
func (g *guard) readsMessage(s *shell.Statement, file string) bool {
	if gitSubcommand(s) != "commit" {
		return false
	}
	argv := arguments(s)
	named, options := false, 0
	for i, a := range argv {
		named = named || a.text == "-F" && i+1 < len(argv) && argv[i+1].text == file
		if g.match(fileOptionRE, a.text) {
			options++
		}
	}
	return named && options == 1
}

/** messageFile is the file that a lone cat writes its heredoc into. */
func (g *guard) messageFile(s *shell.Statement) (string, bool) {
	if len(s.Cmd.Argv) != 1 || s.Cmd.Argv[0].Raw != "cat" || len(s.Redirs) != 2 || !slices.ContainsFunc(s.Redirs, plainBody) {
		return "", false
	}
	for _, r := range s.Redirs {
		if r.Here != nil || r.Op != ">" || r.FD != nil || r.Word == nil || r.Word.Type != "lit" || len(r.Word.Values) != 1 || r.Word.Values[0].Glob {
			continue
		}
		if file := r.Word.Values[0].Text; g.match(messageNameRE, file) && !g.match(unsafeMessageRE, file) {
			return file, true
		}
	}
	return "", false
}

func besideCommit(s *shell.Statement) bool {
	if len(s.Redirs) != 0 {
		return false
	}
	if first := s.Cmd.Argv[0].Raw; first == "cd" || first == "chmod" {
		return true
	}
	return oneOf(gitSubcommand(s), "add", "commit", "log", "rev-parse", "status") &&
		!slices.ContainsFunc(arguments(s), func(a argument) bool { return strings.HasPrefix(a.text, "--ou") })
}

/** commitMessage: the one heredoc is a commit message, and nothing beside it can run it. */
func (g *guard) commitMessage(calls []*shell.Statement) bool {
	var held []*shell.Statement
	for _, s := range calls {
		if hasHeredoc(s) {
			held = append(held, s)
		} else if !besideCommit(s) {
			return false
		}
	}
	if len(held) != 1 {
		return false
	}
	h := held[0]
	if gitSubcommand(h) == "commit" {
		return g.readsMessage(h, "-") && len(h.Redirs) == 1 && plainBody(h.Redirs[0]) && h.Redirs[0].FD == nil
	}
	file, ok := g.messageFile(h)
	return ok && slices.ContainsFunc(calls, func(s *shell.Statement) bool { return g.readsMessage(s, file) })
}
