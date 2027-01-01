// Package phimark answers for scripts/hooks/phi-read-mark.sh and its use of
// scripts/guardrails/phi-egress-lib.sh.
package phimark

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const (
	name     = "phi-read-mark: "
	maxPaths = 256
	plainSep = " \t\r\n;|&<>()'\"`=:,{}"
	wordSep  = " \t\r;|&<>()`=:,{}"
)

var (
	session = regexp.MustCompile(`^[A-Za-z0-9-]{1,64}$`)
	remover = regexp.MustCompile(`^((.*/)?(rm|mv|unlink|shred)|-delete)$`)
)

type call struct {
	input     guards.Input
	loc       shell.Locale
	home, cwd string
	sid       string
	paths     []string
	unsure    bool
}

// Check marks the session when a tool call touches a path under a private root.
// It refuses nothing but what it cannot read or write. It gives no answer for a
// word with a wildcard, which the script expands.
func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if _, err := guards.LookPath(input, "jq"); err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	parsed, ok := input.Call()
	if !ok {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if strings.Contains(parsed.Tool, "\n") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	switch parsed.Tool {
	case "Read", "NotebookRead", "Grep", "Glob", "Bash", "Monitor":
	default:
		return guards.Decision{}, nil
	}
	c := &call{input: input, loc: shell.LocaleFrom(input.Env)}
	c.home, _ = shell.Lookup(input.Env, "HOME")
	text := func(v hookjson.Value) string {
		if v.Kind != hookjson.String {
			return ""
		}
		return strings.TrimRight(v.Text, "\n")
	}
	c.sid = text(parsed.Doc.Fields["session_id"])
	if !session.MatchString(c.sid) {
		return guards.Refuse(name + "invalid session_id\n"), nil
	}
	if c.cwd = text(parsed.Doc.Fields["cwd"]); !strings.HasPrefix(c.cwd, "/") {
		c.cwd = input.Dir
	}
	args := parsed.Doc.Fields["tool_input"].Fields
	switch parsed.Tool {
	case "Read":
		c.add(text(args["file_path"]))
	case "NotebookRead":
		c.add(text(args["notebook_path"]))
	case "Grep", "Glob":
		p := text(args["path"])
		if p == "" {
			p = c.cwd
		}
		c.add(p)
		if pattern := text(args["pattern"]); parsed.Tool == "Glob" && strings.HasPrefix(pattern, "/") {
			if i := strings.IndexAny(pattern, "*?[{"); i >= 0 {
				pattern = pattern[:i]
			}
			c.add(pattern)
		}
	default:
		cmd := text(args["command"])
		joined := strings.ReplaceAll(cmd, "\\\n", "")
		if both := cmd + joined; strings.Contains(both, "$'") || strings.Contains(both, `$"`) {
			return c.mark(), nil
		}
		if c.command(cmd, joined) {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	switch {
	case len(c.paths) == 0:
		return guards.Decision{}, nil
	case len(c.paths) > maxPaths:
		return c.mark(), nil
	}
	if slices.ContainsFunc(c.paths, func(p string) bool { return strings.Contains(p, "\n") }) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	for _, p := range c.paths {
		if c.salusAbove(p) {
			return c.mark(), nil
		}
		canon := c.canon(p)
		if c.unsure {
			return guards.Decision{}, guards.ErrNoAnswer
		}
		if c.salusAbove(canon) {
			return c.mark(), nil
		}
		listed, ok := c.listed(p)
		if listed || !ok {
			return c.mark(), nil
		}
		if c.unsure {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	return guards.Decision{}, nil
}

// command collects the paths a shell command names. It reports true for a
// wildcard word.
func (c *call) command(cmd, joined string) (wildcard bool) {
	words := map[string]bool{}
	separator := func(r rune) bool { return strings.ContainsRune(plainSep, r) }
	for _, text := range []string{cmd, joined} {
		for _, w := range strings.FieldsFunc(text, separator) {
			words[w] = true
		}
		for _, w := range quotedWords(text) {
			words[w] = true
		}
	}
	removes := false
	for w := range words {
		removes = removes || remover.MatchString(w)
		if strings.HasPrefix(w, "/") {
			c.add(w)
		}
	}
	for w := range words {
		if w == "" {
			continue
		}
		if strings.HasPrefix(w, "/") {
			wildcard = wildcard || (removes && strings.ContainsAny(w, "*?["))
			continue
		}
		root, rest := c.cwd, w
		if strings.HasPrefix(w, "~/") {
			root, rest = c.home, w[2:]
		}
		rest = strings.TrimLeft(rest, "/")
		if strings.ContainsAny(rest, "*?[") {
			return true
		}
		p := root + "/" + rest
		if _, err := os.Lstat(c.at(p)); err == nil {
			c.add(p)
		} else if first, _, nested := strings.Cut(rest, "/"); strings.Contains(w, "/") {
			if !nested {
				first = rest
			}
			if info, err := os.Stat(c.at(root + "/" + first)); err == nil && info.IsDir() {
				c.add(p)
			}
		}
	}
	if removes {
		c.add(c.cwd)
	}
	return wildcard
}

// quotedWords splits on unquoted, unescaped blanks and punctuation.
func quotedWords(text string) (out []string) {
	var w []byte
	var q byte
	emit := func() {
		if len(w) > 0 {
			out = append(out, string(w))
		}
		w = w[:0]
	}
	for line := range strings.SplitSeq(text, "\n") {
		for i := 0; i < len(line); i++ {
			switch b := line[i]; {
			case q == '\'':
				if b == q {
					q = 0
				} else {
					w = append(w, b)
				}
			case b == '\\' && i < len(line)-1:
				i++
				w = append(w, line[i])
			case q == '"':
				if b == q {
					q = 0
				} else {
					w = append(w, b)
				}
			case b == '\'' || b == '"':
				q = b
			case strings.IndexByte(wordSep, b) >= 0:
				emit()
			default:
				w = append(w, b)
			}
		}
		if q == 0 {
			emit()
		} else {
			w = append(w, ' ')
		}
	}
	emit()
	return out
}

func (c *call) add(p string) {
	switch {
	case p == "":
	case strings.HasPrefix(p, "/"):
		c.paths = append(c.paths, p)
	default:
		c.paths = append(c.paths, c.cwd+"/"+p)
	}
}

func (c *call) at(p string) string {
	if p == "" || strings.HasPrefix(p, "/") {
		return p
	}
	return c.input.Dir + "/" + p
}

func (c *call) mark() guards.Decision {
	if c.home == "" {
		return guards.Refuse(name + "no HOME to mark " + c.sid + " in\n")
	}
	dir := c.home + "/.himmel/phi-taint"
	err := os.MkdirAll(c.at(dir), 0o777)
	if err == nil {
		err = os.Chmod(c.at(dir), 0o700)
	}
	if err == nil {
		err = os.WriteFile(c.at(dir+"/"+c.sid), nil, 0o666)
	}
	if err != nil {
		return guards.Refuse(name + "cannot write " + dir + "/" + c.sid + "\n")
	}
	return guards.Decision{}
}

func (c *call) exists(p string) bool {
	_, err := os.Stat(c.at(p))
	return err == nil
}

func (c *call) salusAbove(d string) bool {
	for {
		if c.exists(d+"/.salus") || c.exists(d+"/.salus-profile") {
			return true
		}
		i := strings.LastIndexByte(d, '/')
		if i < 0 {
			return false
		}
		d = d[:i]
	}
}

// canon resolves the longest existing part of a path.
func (c *call) canon(path string) string {
	p, rest := path, ""
	for p != "" {
		if c.exists(p) {
			if real, err := filepath.EvalSymlinks(c.at(p)); err == nil {
				c.unsure = c.unsure || strings.Contains(real, "\n")
				return strings.TrimSuffix(real, "/") + rest
			}
		}
		i := strings.LastIndexByte(p, '/')
		if i < 0 {
			break
		}
		p, rest = p[:i], p[i:]+rest
	}
	return path
}

// provable reports whether the absence of a list in d can be trusted.
func (c *call) provable(d string) bool {
	for {
		if _, err := os.Lstat(c.at(d)); err == nil {
			break
		}
		up := "."
		if i := strings.LastIndexByte(d, '/'); i >= 0 {
			if up = d[:i]; up == "" {
				up = "/"
			}
		}
		if d == "." {
			break
		}
		if d == "/" || up == d {
			return true
		}
		d = up
	}
	_, err := os.Stat(c.at(d) + "/.")
	return err == nil
}

func under(path, root string) bool {
	return root == "/" || strings.HasPrefix(path+"/", root+"/")
}

// listed reads the private-root lists. ok is false when a list cannot be read.
func (c *call) listed(path string) (hit, ok bool) {
	if c.home == "" || strings.Contains(c.home, "\n") {
		return false, false
	}
	own, _ := shell.Lookup(c.input.Env, "CLAUDE_GLM_CONFIG_DIR")
	if strings.Contains(own, "\n") {
		return false, false
	}
	dirs := []string{c.home + "/.config/himmel/phi"}
	if own != "" {
		dirs = append(dirs, own)
	}
	if fallback := c.home + "/.config/claude-glm"; own != fallback {
		dirs = append(dirs, fallback)
	}
	canon := c.canon(path)
	for _, list := range []string{"phi-roots", "egress-denylist"} {
		for _, d := range dirs {
			if !c.provable(d) {
				return false, false
			}
			file := d + "/" + list
			if _, err := os.Lstat(c.at(file)); err != nil {
				continue
			}
			if info, err := os.Stat(c.at(file)); err != nil || !info.Mode().IsRegular() {
				return false, false
			}
			raw, err := os.ReadFile(c.at(file))
			if err != nil {
				return false, false
			}
			for line := range strings.SplitSeq(strings.ReplaceAll(string(raw), "\x00", ""), "\n") {
				if c.loc.Unsure(line) {
					c.unsure = true
					continue
				}
				line = c.loc.TrimSpaceRight(c.loc.TrimSpaceLeft(line))
				if line == "" || line[0] == '#' {
					continue
				}
				root := strings.TrimRight(strings.ReplaceAll(line, `\`, "/"), "/")
				if root == "" {
					root = "/"
				}
				real := c.canon(root)
				hit = hit || under(path, root) || under(canon, root) || under(path, real) ||
					under(canon, real) || under(root, path) || under(real, canon)
			}
		}
	}
	return hit, true
}
