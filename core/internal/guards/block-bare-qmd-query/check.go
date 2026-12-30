// Package bareqmd answers as scripts/hooks/block-bare-qmd-query.sh, for the
// commands that name none of the words its full reader is run for.
package bareqmd

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const (
	name       = "block-bare-qmd-query: "
	scriptPath = "/scripts/hooks/block-bare-qmd-query.sh"
	maxChecks  = 64
	maxBytes   = 16384
	maxGrown   = 1 << 20
	// The script hands a re-read command to jq as one argument, which the
	// kernel caps.
	maxArgument = 131000
)

type check struct {
	input  guards.Input
	script string
	tool   string
	checks int
	// single says that the input is one call whose tool name is one line, the
	// only shape whose re-read call is rebuilt here.
	single bool
}

func noAnswer(reason string) error { return fmt.Errorf("%w: %s", guards.ErrNoAnswer, reason) }

// Check answers one call, or gives ErrNoAnswer.
func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if v, _ := shell.Lookup(input.Env, "QMD_UNBOUNDED_OK"); v == "1" {
		return guards.Decision{}, nil
	}
	script := input.Script
	if script == "" {
		script = input.Root + scriptPath
	}
	if !filepath.IsAbs(script) {
		return guards.Decision{}, noAnswer("script path")
	}
	hooks := filepath.Dir(script)
	if !readable(hooks + "/lib/hook-jq.sh") {
		return guards.Decision{}, noAnswer("library")
	}
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Refuse(name + "jq not on PATH - refusing to evaluate; install jq\n"), nil
	}
	for _, tool := range []string{"tr", "sed", "awk", "grep", "cat", "dirname"} {
		if _, err := guards.LookPath(input, tool); err != nil {
			return guards.Decision{}, noAnswer("program missing")
		}
	}
	payload, _, _ := strings.Cut(string(input.Payload), "\x00")
	if strings.TrimLeft(payload, " \t\n\v\f\r") == "" {
		return guards.Refuse(name + "empty/blank stdin - failing closed\n"), nil
	}
	if shell.LocaleFrom(input.Env).TrimSpaceLeft(payload) == "" {
		return guards.Decision{}, noAnswer("blank in this locale")
	}
	c := &check{input: input, script: script}
	cmd, err := c.read(payload)
	if err != nil {
		if errors.Is(err, guards.ErrNoAnswer) {
			return guards.Decision{}, err
		}
		return guards.Refuse(name + "malformed/truncated JSON on stdin - failing closed\n"), nil
	}
	if c.tool != "Bash" && c.tool != "" || cmd == "" {
		return guards.Decision{}, nil
	}
	if !readable(hooks + "/../lib/guard-empty-expansion.sh") {
		return guards.Decision{}, noAnswer("library")
	}
	depth, ok := expansionDepth(input.Env)
	if !ok {
		return guards.Decision{}, noAnswer("expansion depth")
	}
	return c.judge(cmd, depth)
}

// read is the jq program of the script, followed by the two cuts bash makes.
func (c *check) read(payload string) (string, error) {
	docs, err := hookjson.Stream(payload)
	if err != nil {
		return "", err
	}
	nul := false
	result, err := hookjson.Each(docs, func(doc hookjson.Value) (string, error) {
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
		c.single = len(docs) == 1 && !strings.Contains(tool, "\n")
		nul = nul || strings.ContainsRune(tool, 0) || strings.ContainsRune(cmd.Text, 0)
		return tool + "\n" + cmd.Text, nil
	})
	if err != nil {
		return "", err
	}
	if nul {
		return "", noAnswer("NUL byte")
	}
	tool, cmd, found := strings.Cut(result, "\n")
	if !found {
		cmd = result
	}
	c.tool = strings.TrimSuffix(tool, "\r")
	return cmd, nil
}

// judge is the script from its expansion re-read on, for a command already read.
func (c *check) judge(cmd string, depth int) (guards.Decision, error) {
	if named(cmd) {
		return guards.Decision{}, noAnswer(namedClass(cmd))
	}
	if strings.Contains(cmd, "$") {
		if depth >= 4 {
			return guards.Decision{}, noAnswer("expansion depth")
		}
		d, err := c.recheck(cmd, depth)
		if err != nil || d.Refuse {
			return d, err
		}
	}
	c.checks = 0
	denied, err := c.scan(cmd)
	if err != nil || !denied {
		return guards.Decision{}, err
	}
	return c.refusal()
}

func lowerASCII(s string) string {
	b := []byte(s)
	for i, x := range b {
		if x >= 'A' && x <= 'Z' {
			b[i] = x + 'a' - 'A'
		}
	}
	return string(b)
}

// forms is the text the script looks in for the words that start its full
// reader: the command in lower case, then the same without quoting.
func forms(cmd string) string {
	breaks := strings.NewReplacer("\n", ";", "\r", ";")
	lower := breaks.Replace(lowerASCII(cmd))
	crude := breaks.Replace(lowerASCII(strings.ReplaceAll(cmd, "\\\n", "")))
	crude = strings.ReplaceAll(crude, "$'", "'")
	crude = strings.ReplaceAll(crude, `$"`, `"`)
	return lower + strings.NewReplacer(`"`, "", `'`, "", `\`, "").Replace(crude)
}

var fullReader = []string{"qmd", "$'", `$"`, "tmux", "screen", "pwsh", "powershell"}

func named(cmd string) bool {
	text := forms(cmd)
	for _, word := range fullReader {
		if strings.Contains(text, word) {
			return true
		}
	}
	return false
}

func namedClass(cmd string) string {
	text := forms(cmd)
	switch {
	case strings.Contains(text, "qmd-bounded.sh"):
		return "names qmd-bounded.sh"
	case strings.Contains(text, "qmd"):
		return "names qmd"
	case strings.Contains(text, "$'") || strings.Contains(text, `$"`):
		return "$-quoted string"
	}
	return "names a terminal multiplexer or PowerShell"
}

// scan is qmd_check for a command that does not start the full reader.
func (c *check) scan(cmd string) (bool, error) {
	c.checks++
	if c.checks > maxChecks {
		return false, noAnswer("too many re-reads")
	}
	resolved, changed, err := resolveVars(cmd)
	if err != nil {
		return false, err
	}
	if changed {
		denied, err := c.scan(resolved)
		if err != nil || denied {
			return denied, err
		}
	}
	if named(cmd) {
		return false, noAnswer(namedClass(cmd))
	}
	if !strings.ContainsAny(cmd, "*?[$`") {
		return false, nil
	}
	words, ok, err := unquoted(cmd)
	if err != nil || !ok {
		return false, err
	}
	p := &programs{}
	p.check(lowerASCII(words), 0, false)
	if p.unsure {
		return false, noAnswer("glob form")
	}
	return p.denied, nil
}

const programRefusal = name + `a word in this command's program position is a command substitution, a glob, a variable bound at run time or a function, so the guard cannot rule out that it runs a qmd search; it is refused (it is not necessarily a bare qmd call).

Spell the program out in the command: run a substitution in its own call and write its printed value in, or write the literal name a glob, a variable or a function stands for. A real qmd search runs under the group deadline:
    bash %s query -c <collection> "<question>"

Bypass (deliberate, session-sticky): launch with QMD_UNBOUNDED_OK=1.
`

func (c *check) refusal() (guards.Decision, error) {
	lib := filepath.Join(filepath.Dir(c.script), "..", "lib")
	if info, err := os.Stat(lib); err != nil || !info.IsDir() {
		return guards.Decision{}, noAnswer("library folder")
	}
	return guards.Refuse(fmt.Sprintf(programRefusal, lib+"/qmd-bounded.sh")), nil
}

func readable(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	return err == nil && !info.IsDir()
}

// assignment is leftmost-longest, as bash matches it.
var assignment = longest(`(^|[;&| \t\n\v\f\r(){])([A-Za-z_][A-Za-z0-9_]*)=("[^"$` + "`" + `\\]*"|'[^']*'|[^ \t\n\v\f\r;&|$` + "`" + `()"'\\<>]*)`)

func longest(expr string) *regexp.Regexp {
	re := regexp.MustCompile(expr)
	re.Longest()
	return re
}

func word(b byte) bool {
	return b == '_' || b >= '0' && b <= '9' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z'
}

// resolveVars puts each literal assignment's value where the name is used after
// it.
func resolveVars(cmd string) (string, bool, error) {
	if !strings.Contains(cmd, "=") || !strings.Contains(cmd, "$") || len(cmd) > maxBytes {
		return cmd, false, nil
	}
	var ends []int
	var names, values []string
	for rest, base := cmd, 0; ; {
		m := assignment.FindStringSubmatchIndex(rest)
		if m == nil {
			break
		}
		value := rest[m[6]:m[7]]
		if len(value) >= 2 && (value[0] == '"' || value[0] == '\'') && value[len(value)-1] == value[0] {
			value = value[1 : len(value)-1]
		}
		if strings.ContainsAny(value, `&\`) {
			return "", false, noAnswer("assigned value")
		}
		base += m[1]
		ends, names, values = append(ends, base), append(names, rest[m[4]:m[5]]), append(values, value)
		rest = rest[m[1]:]
	}
	out := cmd
	for k := len(ends) - 1; k >= 0; k-- {
		mark, nm := fmt.Sprintf("\x01%d\x02", k), "$"+names[k]
		tail := strings.ReplaceAll(out[ends[k]:], "${"+names[k]+"}", mark)
		var b strings.Builder
		for {
			before, after, found := strings.Cut(tail, nm)
			if !found {
				break
			}
			b.WriteString(before)
			if after != "" && word(after[0]) {
				b.WriteString(nm)
			} else {
				b.WriteString(mark)
			}
			tail = after
		}
		out = out[:ends[k]] + b.String() + tail
		if len(out) > maxGrown {
			return "", false, noAnswer("very long after its variables")
		}
	}
	for k, value := range values {
		mark := fmt.Sprintf("\x01%d\x02", k)
		if len(out)+strings.Count(out, mark)*len(value) > maxGrown {
			return "", false, noAnswer("very long after its variables")
		}
		out = strings.ReplaceAll(out, mark, value)
	}
	return out, out != cmd, nil
}
