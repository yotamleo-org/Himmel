package dispatch

import (
	"errors"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"himmel/core/internal/shell"
)

// When is a row's trigger on the parsed command: the row runs when one of its
// programs, flags or path words is there. A row without one always runs, and so
// does every row when the parse is unsure.
type When struct {
	Programs []string `json:"programs,omitempty"`
	Flags    []string `json:"flags,omitempty"`
	Paths    []string `json:"paths,omitempty"`
}

func (w *When) valid() error {
	all := slices.Concat(w.Programs, w.Flags, w.Paths)
	if len(all) == 0 || slices.Contains(all, "") {
		return errors.New("a trigger names nothing, or an empty word")
	}
	for _, f := range w.Flags {
		if len(f) < 2 || f[0] != '-' || f == "--" || strings.Contains(f, "=") {
			return errors.New("a trigger flag is written -x or --name")
		}
	}
	return nil
}

type parsed struct {
	programs, words []string
	// moved says that a path word may stand for a place it does not name.
	moved bool
}

func (w *When) matches(p parsed) bool {
	if slices.ContainsFunc(w.Programs, func(name string) bool { return slices.Contains(p.programs, name) }) {
		return true
	}
	if len(w.Paths) > 0 && p.moved {
		return true
	}
	return slices.ContainsFunc(p.words, func(word string) bool {
		return slices.ContainsFunc(w.Paths, func(path string) bool { return strings.Contains(word, path) }) ||
			slices.ContainsFunc(w.Flags, func(flag string) bool { return isFlag(word, flag) })
	})
}

// isFlag also takes a short flag inside a bundle and a long flag cut short.
func isFlag(word, flag string) bool {
	if len(word) < 2 || word[0] != '-' {
		return false
	}
	if flag[1] != '-' {
		return word[1] != '-' && strings.IndexByte(word[1:], flag[1]) >= 0
	}
	name, _, _ := strings.Cut(word, "=")
	return len(name) > 2 && strings.HasPrefix(flag, name)
}

// runsNoWords are the programs that run none of their words as a command. Every
// other program, a wrapper or a shell included, makes the parse unsure.
var runsNoWords = map[string]bool{
	"basename": true, "cat": true, "cd": true, "cp": true, "date": true, "dirname": true, "echo": true,
	"false": true, "git": true, "grep": true, "head": true, "ls": true, "mkdir": true, "mv": true,
	"pwd": true, "rg": true, "rm": true, "sleep": true, "tail": true, "touch": true, "true": true, "wc": true,
}

var readingGit =map[string]bool{"diff": true, "log": true, "ls-files": true, "rev-parse": true, "show": true, "status": true}

// parseCommand reads a command made of plain calls, joined by ; & && || and
// pipes, whose words are literal. Anything else is unsure.
func parseCommand(command string) (p parsed, sure bool) {
	for _, c := range []byte(command) {
		if c != '\n' && c != '\t' && (c < ' ' || c > '~') {
			return parsed{}, false
		}
	}
	file, err := shell.Parse(strings.NewReader(command))
	if err != nil || len(file.Last) > 0 {
		return parsed{}, false
	}
	for _, s := range file.Stmts {
		if !p.statement(s) {
			return parsed{}, false
		}
	}
	return p, len(p.programs) > 0
}

func (p *parsed) statement(s *syntax.Stmt) bool {
	if len(s.Comments) > 0 || s.Coprocess || s.Disown {
		return false
	}
	for _, r := range s.Redirs {
		switch r.Op {
		case syntax.RdrOut, syntax.AppOut, syntax.RdrIn, syntax.DplOut, syntax.DplIn, syntax.RdrAll, syntax.AppAll, syntax.RdrClob:
		default:
			return false
		}
		word, ok := literalWord(r.Word)
		if !ok || r.N != nil && strings.HasPrefix(r.N.Value, "{") {
			return false
		}
		p.words = append(p.words, word)
	}
	switch c := s.Cmd.(type) {
	case *syntax.BinaryCmd:
		return p.statement(c.X) && p.statement(c.Y)
	case *syntax.CallExpr:
		return p.call(c)
	}
	return false
}

func (p *parsed) call(c *syntax.CallExpr) bool {
	if len(c.Assigns) > 0 || len(c.Args) == 0 {
		return false
	}
	words := make([]string, len(c.Args))
	for i, w := range c.Args {
		word, ok := literalWord(w)
		if !ok {
			return false
		}
		words[i] = word
	}
	name, args := words[0], words[1:]
	if !runsNoWords[name] {
		return false
	}
	switch name {
	case "cd":
		p.moved = true
	case "git":
		for len(args) > 1 && args[0] == "-C" {
			p.moved, args = true, args[2:]
		}
		if len(args) == 0 || !readingGit[args[0]] {
			return false
		}
	case "rg":
		if slices.ContainsFunc(args, func(a string) bool {
			return strings.HasPrefix(a, "--pre") || strings.HasPrefix(a, "--hostname-bin")
		}) {
			return false
		}
	}
	p.programs = append(p.programs, name)
	p.words = append(p.words, words...)
	return true
}

// literalWord gives the text of a word that Bash passes on as it is written,
// its quotes taken off. A glob, a brace, a tilde, an escape or an expansion
// makes it unsure.
func literalWord(w *syntax.Word) (string, bool) {
	if w == nil {
		return "", false
	}
	var b strings.Builder
	for i, part := range w.Parts {
		switch p := part.(type) {
		case *syntax.Lit:
			if strings.ContainsAny(p.Value, "\\*?[{}") || i == 0 && strings.HasPrefix(p.Value, "~") || strings.Contains(p.Value, "=~") || strings.Contains(p.Value, ":~") {
				return "", false
			}
			b.WriteString(p.Value)
		case *syntax.SglQuoted:
			if p.Dollar {
				return "", false
			}
			b.WriteString(p.Value)
		case *syntax.DblQuoted:
			if p.Dollar {
				return "", false
			}
			for _, inner := range p.Parts {
				lit, ok := inner.(*syntax.Lit)
				if !ok || strings.Contains(lit.Value, `\`) {
					return "", false
				}
				b.WriteString(lit.Value)
			}
		default:
			return "", false
		}
	}
	return b.String(), true
}
