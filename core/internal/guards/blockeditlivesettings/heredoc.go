package blockeditlivesettings

import (
	"strings"

	"himmel/core/internal/shell"
)

type catCommands struct {
	parts   []string
	heredoc bool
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
	if err != nil {
		return
	}
	list, err := shell.Model(file, shell.Env{Home: g.home})
	if err != nil {
		return
	}
	var c catCommands
	if !c.all(list) || !c.heredoc {
		return
	}
	if text := chomp(strings.Join(c.parts, " ; ")); text != "" {
		g.cmd = text
	}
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
	if len(s.Cmd.Assigns) != 0 || len(argv) == 0 || argv[0].Type != "lit" || !oneOf(argv[0].Raw, "cat", "tee") || !c.inWords(argv) {
		return false
	}
	var text []string
	for _, w := range argv {
		n := 1
		if w.Type == "lit" {
			n = len(w.Values)
		}
		for range n {
			text = append(text, w.Raw)
		}
	}
	for _, r := range s.Redirs {
		if r.Here != nil {
			if r.Here.Text == nil || strings.Contains(*r.Here.Text, `\`) {
				return false
			}
			c.heredoc = true
			continue
		}
		if r.Op != ">" && r.Op != ">>" || r.Word == nil || r.Word.Type != "lit" || len(r.Word.Values) != 1 ||
			strings.HasPrefix(r.Word.Raw, "/dev/") || strings.HasPrefix(r.Word.Raw, "/proc/") {
			return false
		}
		fd := ""
		if r.FD != nil {
			fd = *r.FD
		}
		text = append(text, fd+r.Op+" "+r.Word.Raw)
	}
	c.parts = append(c.parts, strings.Join(text, " "))
	return true
}
