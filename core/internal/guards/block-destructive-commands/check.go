// Package destructive answers as scripts/hooks/block-destructive-commands.sh.
package destructive

import (
	"errors"
	"fmt"
	"regexp"
	"runtime"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

const (
	name          = "block-destructive-commands: "
	maxExpansions = 256
	tooMany       = "more than 256 expansions at command position"
)

var textOpener = regexp.MustCompile(`(?:cat[ \t]*>>?[ \t]*"?([^"<]*)"?[ \t]*|cat[ \t]*|python[0-9.]*[ \t][-IBEsu \t]*)<<(-?)[ \t]*["']([A-Za-z0-9_]+)["'][ \t]*(?:>>?[ \t]*"?([^"]*)"?)?$`)

var dotName = regexp.MustCompile(`(?:^|/)\.[A-Za-z]`)

type check struct {
	env    []string
	dir    string
	loc    shell.Locale
	home   string
	tool   string
	cmd    string
	lower  string
	joined string
	bare   string
	libs   libraries

	cwdUnknown bool
	cd         bool
	top        bool
	protected  string
	rmFlag     bool
	rmBlind    bool
}

func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if v, _ := shell.Lookup(input.Env, "DESTRUCTIVE_OK"); v == "1" {
		return guards.Decision{}, nil
	}
	libs := librariesOf(input)
	defer func() {
		if d.Refuse {
			d.Message = libs.warning + d.Message
		}
	}()
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Refuse(name + "jq not on PATH - refusing to evaluate; install jq\n"), err
	}
	loc := shell.LocaleFrom(input.Env)
	payload, _, _ := strings.Cut(string(input.Payload), "\x00")
	if runtime.GOOS != "darwin" && payload != "" && strings.TrimSpace(payload) == "" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if loc.TrimSpaceLeft(payload) == "" {
		return guards.Refuse(name + "empty/blank stdin - failing closed\n"), errors.New("empty input")
	}
	result, err := request(payload)
	if err != nil {
		return guards.Refuse(name + "malformed/truncated JSON on stdin - failing closed\n"), err
	}
	tool, _, _ := strings.Cut(result, "\n")
	cmd := result
	if len(tool) < len(result) {
		cmd = result[len(tool)+1:]
	}
	tool = strings.TrimSuffix(tool, "\r")
	if tool != "Bash" && tool != "" {
		return guards.Decision{}, nil
	}
	if loc.Unsure(cmd) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if libs.switchWords == nil || libs.switchRepos == nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if tool == "Bash" && strings.Contains(payload, `"cwd"`) && buildFolders(cmd) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	wrapped := strings.Contains(cmd, "rtk")
	if !wrapped {
		d = inspect(input, libs, loc, tool, cmd, unwrap.SettingsFrom(input.Env), &wrapped)
	}
	if wrapped || d.Refuse && tool == "Bash" && textBlock(cmd) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return d, nil
}

// textBlock says that the script may leave a heredoc body out of cmd: one with
// a quoted end word that goes into a file or to Python.
func textBlock(cmd string) bool {
	lines := strings.Split(cmd, "\n")
	for i, line := range lines {
		m := textOpener.FindStringSubmatch(line)
		if m == nil || m[1]+m[4] == "" && !strings.Contains(line, "python") || dotName.MatchString(m[1]+m[4]) {
			continue
		}
		for _, end := range lines[i+1:] {
			if m[2] == "-" {
				end = strings.TrimLeft(end, "\t")
			}
			if end == m[3] {
				return true
			}
		}
	}
	return false
}

func request(payload string) (string, error) {
	docs, err := hookjson.Stream(payload)
	if err != nil {
		return "", err
	}
	return hookjson.Each(docs, func(doc hookjson.Value) (string, error) {
		if !doc.Truthy() {
			return "", errors.New("the input is not a request")
		}
		args, _ := doc.Get("tool_input")
		cmd := hookjson.Value{}
		if args.Kind == hookjson.Object {
			if cmd = args.Fields["command"]; cmd.Kind == hookjson.Null {
				cmd = args.Fields["cmd"]
			}
		}
		if cmd.Kind != hookjson.Null && cmd.Kind != hookjson.String {
			return "", errors.New("the command is not text")
		}
		tool := ""
		if v, _ := doc.Get("tool_name"); v.Truthy() {
			tool = v.ToString()
		}
		return tool + "\n" + cmd.Text, nil
	})
}

func inspect(input guards.Input, libs libraries, loc shell.Locale, tool, cmd string, set unwrap.Settings, wrapped *bool) (d guards.Decision) {
	defer guards.Caught(&d)
	if cmd == "" {
		return guards.Decision{}
	}
	c := &check{env: input.Env, dir: input.Dir, loc: loc, tool: tool, cmd: cmd, top: true, libs: libs}
	c.home, _ = shell.Lookup(c.env, "HOME")
	if c.guestCommand() {
		return guards.Decision{}
	}
	if libs.unwrap != "" {
		return guards.Refuse(libs.unwrap)
	}
	res := unwrap.Run(loc, cmd, set, func(child string, next unwrap.Settings) (bool, string) {
		*wrapped = *wrapped || strings.Contains(child, "rtk")
		r := inspect(input, libs, loc, "Bash", strings.TrimRight(hookjson.Repair(child), "\n"), next, wrapped)
		return r.Refuse, libs.warning + r.Message
	})
	if res.Refused {
		return guards.Refuse(res.Message)
	}
	c.cwdUnknown = res.CwdUnknown
	if set.Depth == 0 && c.scratchOnly() {
		return guards.Decision{}
	}
	c.run()
	return guards.Decision{}
}

func deny(reason string) {
	guards.Deny(name + "destructive command refused (" + reason + "); bypass: DESTRUCTIVE_OK=1 in the launching shell (per run)\n")
}

func (c *check) guestCommand() bool {
	m := guestExec.Find(c.loc, c.cmd)
	if m == nil {
		return false
	}
	project, _ := shell.Lookup(c.env, "CLAUDE_PROJECT_DIR")
	return m[1] == "" || m[1] == "./" || (project != "" && m[1] == strings.TrimSuffix(project, "/")+"/")
}

func lower(s string) string {
	return strings.Map(func(r rune) rune {
		if r >= 'A' && r <= 'Z' {
			return r + 'a' - 'A'
		}
		return r
	}, s)
}

func (c *check) prepare() {
	text := lower(c.cmd)
	breaks := strings.NewReplacer("\n", ";", "\r", ";")
	c.lower = breaks.Replace(text)
	c.joined = c.lower
	if strings.Contains(c.cmd, "\\\n") || strings.Contains(c.cmd, "\\\r\n") {
		text = strings.TrimRight(text, "\n")
		text = strings.ReplaceAll(text, "\\\r\n", "")
		c.joined = breaks.Replace(strings.ReplaceAll(text, "\\\n", ""))
	}
	c.bare = c.joined
	if strings.Contains(c.joined, "$") {
		c.bare = c.stripExpansions(c.joined)
	}
}

func (c *check) stripExpansions(s string) string {
	for n := 0; ; n++ {
		m := leadExpansion.Find(c.loc, s)
		if m == nil {
			return s
		}
		if n >= maxExpansions {
			deny(tooMany)
		}
		s = strings.Replace(s, m[0], m[1], 1)
	}
}

func (c *check) contains(p *shell.ERE) bool {
	return p.Match(c.loc, c.lower) ||
		(c.joined != c.lower && p.Match(c.loc, c.joined)) ||
		(c.bare != c.joined && p.Match(c.loc, c.bare))
}

func (c *check) apply(rules ...rule) {
	for _, r := range rules {
		for _, p := range r.patterns {
			if c.contains(p) {
				deny(r.message)
			}
		}
	}
}

func (c *check) run() {
	c.prepare()
	if v, _ := shell.Lookup(c.env, "HIMMEL_CONSOLE_LEG"); v == "1" && c.contains(vmPort) {
		deny("raw ssh to a test VM port; drive the guest with: bash scripts/vm/guest-exec.sh <vm> -- '<cmd>'")
	}
	if c.libs.grammar != "" {
		guards.Deny(c.libs.grammar)
	}
	long := c.removals()
	c.apply(beforeGit...)
	c.gitAndGh(long)
	c.apply(tagDelete)
	if c.contains(branchDelete) && upperD.Match(c.loc, c.cmd) {
		deny("git branch -D")
	}
	c.apply(afterGit...)
	if c.downloadThenRun(c.lower) || c.downloadThenRun(c.joined) {
		deny("remote exec download-then-run")
	}
}

func (c *check) downloadThenRun(s string) bool {
	for {
		m := downloadTo.Find(c.loc, s)
		if m == nil {
			return false
		}
		target, option := m[7], m[5]
		if target == "" {
			target = m[8]
		}
		if !strings.HasPrefix(option, "--") && strings.HasSuffix(m[0], option+target) {
			_, tail, _ := strings.Cut(option, "o")
			target = tail + target
		}
		_, s, _ = strings.Cut(s, m[0])
		var literal strings.Builder
		for _, r := range target {
			switch {
			case c.loc.IsAlnum(r) || strings.ContainsRune("_/~-", r):
				literal.WriteRune(r)
			case r == ' ':
				literal.WriteString("[[:space:]]")
			case r == '^' || r == '\\':
				literal.WriteString(`\` + string(r))
			default:
				fmt.Fprintf(&literal, "[%c]", r)
			}
		}
		tail := literal.String() + notPathAfter
		if shell.NewERE(runInterp+tail).Match(c.loc, s) || shell.NewERE(runBare+tail).Match(c.loc, s) {
			return true
		}
	}
}
