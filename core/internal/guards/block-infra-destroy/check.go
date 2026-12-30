// Package infradestroy answers for scripts/hooks/block-infra-destroy.sh.
package infradestroy

import (
	"encoding/json"
	"os"
	"slices"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

const (
	name     = "block-infra-destroy: "
	flatSpan = 256
)

type rule struct {
	ID      string   `json:"id"`
	Bins    []string `json:"bins"`
	ArgvAll []string `json:"argv_all"`
	ArgvAny []string `json:"argv_any"`
	TextAny []string `json:"text_any"`
	Always  bool     `json:"always"`
	Note    string   `json:"note"`
}

type table struct {
	Runners []string `json:"runners"`
	Rules   []rule   `json:"rules"`
}

type check struct {
	table
	loc        shell.Locale
	lower      string
	powerShell bool
	handBack   bool
}

// Check refuses one-step destruction of infrastructure, databases and docker
// data. It gives no answer where the script does more than read the words.
func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if v, _ := shell.Lookup(input.Env, "INFRADESTROYOK"); v == "1" {
		return guards.Decision{}, nil
	}
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	call, ok := input.Call()
	if !ok {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if call.Tool != "Bash" && call.Tool != "PowerShell" {
		return guards.Decision{}, nil
	}
	args := call.Doc.Fields["tool_input"]
	cmd := strings.ReplaceAll(args.Fields["command"].Text, "\r", "")
	cmd = strings.TrimRight(cmd, "\n")
	if cmd == "" {
		return guards.Decision{}, nil
	}
	loc := shell.LocaleFrom(input.Env)
	script := input.Script
	if script == "" {
		script = input.Root + "/scripts/hooks/block-infra-destroy.sh"
	} else if !strings.HasPrefix(script, "/") {
		script = input.Dir + "/" + script
	}
	raw, err := os.ReadFile(script[:strings.LastIndexByte(script, '/')] + "/infra-destroy-verbs.json")
	c := &check{loc: loc, powerShell: call.Tool == "PowerShell"}
	if err != nil || json.Unmarshal(raw, &c.table) != nil || len(c.Rules) == 0 {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	d = c.inspect(cmd, unwrap.SettingsFrom(input.Env))
	if c.handBack {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return d, nil
}

func (c *check) inspect(cmd string, set unwrap.Settings) (d guards.Decision) {
	defer guards.Caught(&d)
	// The script reads the substitutions of such a heredoc with a shell parser,
	// in a wrapped body as much as in the command itself.
	_, after, heredoc := strings.Cut(cmd, "<<")
	if c.loc.Unsure(cmd) || heredoc && !c.powerShell && (strings.Contains(after, "$(") || strings.Contains(after, "`")) {
		c.handBack = true
		return guards.Decision{}
	}
	var res unwrap.Result
	if !c.powerShell {
		res = unwrap.Run(c.loc, cmd, set, func(child string, next unwrap.Settings) (bool, string) {
			inner := *c
			r := inner.inspect(strings.TrimRight(strings.ReplaceAll(hookjson.Repair(child), "\r", ""), "\n"), next)
			c.handBack = c.handBack || inner.handBack
			return r.Refuse, r.Message
		})
		if res.Refused {
			return guards.Refuse(res.Message)
		}
	}
	c.lower = lower(cmd)
	if res.Tokenized {
		for _, words := range res.Segments {
			c.scan(words, "")
		}
		return guards.Decision{}
	}
	flat := strings.NewReplacer(";", " ", "&", " ", "|", " ", "(", " ", ")", " ", `"`, " ", "'", " ", "`", " ", "\n", " ")
	words := fields(flat.Replace(cmd))
	for k, w := range words {
		b := binary(w)
		if strings.Contains(b, "$") {
			b = "*"
		} else if !c.names(b) {
			continue
		}
		if len(words)-k-1 > flatSpan {
			deny("more than 256 words follow a command word in a command this guard cannot tokenize", "flat-scan-span")
		}
		c.scan(words[k:], b)
	}
	return guards.Decision{}
}

func (c *check) names(bin string) bool {
	return slices.Contains(c.Runners, bin) ||
		slices.ContainsFunc(c.Rules, func(r rule) bool { return slices.Contains(r.Bins, bin) })
}

func (c *check) scan(words []string, bin string) {
	if len(words) == 0 {
		return
	}
	if bin == "" {
		bin = binary(words[0])
	}
	bin = unknown(bin)
	words = words[1:]
	if slices.Contains(c.Runners, bin) {
	options:
		for len(words) > 0 {
			switch w := words[0]; {
			case w == "-c" || w == "--call":
				words = words[1:]
				if len(words) > 0 {
					line, _, _ := strings.Cut(words[0], "\n")
					c.scan(fields(line), "")
					words = words[1:]
				}
			case w == "-p" || w == "--package" || w == "-w" || w == "--workspace" || w == "--prefix" || w == "--cache":
				words = words[min(2, len(words)):]
			case strings.HasPrefix(w, "-") || w == "dlx" || w == "exec" || w == "run" || w == "x":
				words = words[1:]
			default:
				break options
			}
		}
		if len(words) == 0 {
			return
		}
		bin, words = unknown(binary(words[0])), words[1:]
	}
	c.evaluate(bin, words)
}

func (c *check) evaluate(bin string, args []string) {
	matches := func(pattern string) bool {
		p := shell.NewERE(pattern)
		return slices.ContainsFunc(args, func(w string) bool { return p.Match(c.loc, w) })
	}
	for _, r := range c.Rules {
		if bin != "*" && !slices.Contains(r.Bins, bin) {
			continue
		}
		if r.Always {
			if bin == "*" {
				continue
			}
			deny(r.Note, r.ID)
		}
		for _, p := range r.TextAny {
			if shell.NewERE(p).Match(c.loc, c.lower) {
				deny(r.Note, r.ID)
			}
		}
		if len(r.ArgvAll) == 0 && len(r.ArgvAny) == 0 {
			continue
		}
		if !slices.ContainsFunc(r.ArgvAll, func(p string) bool { return !matches(p) }) &&
			(len(r.ArgvAny) == 0 || slices.ContainsFunc(r.ArgvAny, matches)) {
			deny(r.Note, r.ID)
		}
	}
}

func deny(note, id string) {
	guards.Deny(name + "denied - " + note + " (" + id + ").\n" +
		"    This command destroys infra, database or docker data in one step.\n" +
		"    Run it yourself in your own shell, or relaunch with INFRADESTROYOK=1 set in the launching shell.\n" +
		"    Verbs table: scripts/hooks/infra-destroy-verbs.json\n")
}

func fields(s string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return r == ' ' || r == '\t' || r == '\n' })
}

func unknown(bin string) string {
	if strings.ContainsAny(bin, "$`") {
		return "*"
	}
	return bin
}

// binary is the lower-cased name of a command word, without folders or suffix.
func binary(w string) string {
	b := lower(w[strings.LastIndexAny(w, `/\`)+1:])
	return strings.TrimSuffix(strings.TrimSuffix(b, ".exe"), ".cmd")
}

func lower(s string) string {
	return strings.Map(func(r rune) rune {
		if r >= 'A' && r <= 'Z' {
			return r + 'a' - 'A'
		}
		return r
	}, s)
}
