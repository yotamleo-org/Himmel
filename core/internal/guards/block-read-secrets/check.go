// Package readsecrets answers as scripts/hooks/block-read-secrets.sh where the
// call is plainly allowed; every other call gets no answer. It never refuses.
package readsecrets

import (
	"os"
	"path/filepath"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

const (
	name       = "block-read-secrets: "
	scriptPath = "scripts/hooks/block-read-secrets.sh"
)

// bashReads are the variables that change what the script or its bash does.
var bashReads = []string{
	"BASHOPTS", "BASH_COMPAT", "BASH_ENV", "BASH_XTRACEFD", "CR_FLOOR_KEY_DIR", "GLOBIGNORE", "GREP_OPTIONS",
	"GUARD_EXPANSION_DEPTH", "GUARD_UNWRAP_CWD", "GUARD_UNWRAP_DEPTH", "GUARD_UNWRAP_NOSKIP", "GUARD_UNWRAP_XKEPT",
	"GU_QUOTE_ARGS", "IFS", "POSIXLY_CORRECT", "RS_AST_TOP_CMD", "RS_SKIP_CLAUSES", "RS_UNROLL_DEPTH", "SHELLOPTS",
}

// sourced are the files without which the script refuses or says something.
var sourced = []string{
	"../guardrails/lib.sh", "lib/hook-jq.sh", "lib/guard-unwrap.sh", "lib/shell-tokenize.sh",
	"../lib/guard-empty-expansion.sh",
}

func Check(in guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if allows(in) {
		return guards.Decision{}, nil
	}
	return guards.Decision{}, guards.ErrNoAnswer
}

type call struct{ tool, file, path, command string }

func allows(in guards.Input) bool {
	for _, v := range bashReads {
		if _, ok := shell.Lookup(in.Env, v); ok {
			return false
		}
	}
	for _, v := range in.Env {
		if strings.HasPrefix(v, "BASH_FUNC_") {
			return false
		}
	}
	home, _ := shell.Lookup(in.Env, "HOME")
	c, ok := read(in.Payload)
	if !ok || !strings.HasPrefix(home, "/") || !strings.HasPrefix(in.Dir, "/") {
		return false
	}
	script := in.Script
	if script == "" {
		script = filepath.Join(in.Root, scriptPath)
	}
	hooks := filepath.Dir(script)
	for _, f := range sourced {
		h, err := os.Open(hooks + "/" + f)
		if err != nil || h.Close() != nil {
			return false
		}
	}
	if _, err := guards.LookPath(in, "jq"); err != nil {
		return false
	}
	tokens, ok := tokenPaths(hooks + "/../harnesses")
	if !ok {
		return false
	}
	if codex, _ := shell.Lookup(in.Env, "CODEX_HOME"); codex != "" {
		if !strings.HasPrefix(codex, "/") {
			codex = in.Dir + "/" + codex
		}
		real, err := filepath.EvalSymlinks(codex)
		if err != nil || strings.ContainsAny(codex+real, "*?[]\\\n") {
			return false
		}
		for _, d := range []string{filepath.Clean(codex), real} {
			tokens = append(tokens, strings.ToLower(d)+"/auth.json")
		}
	}
	p := &proof{dir: in.Dir, home: home, tokens: tokens, in: in, script: script, proven: map[string]bool{}}
	switch c.tool {
	case "Read":
		return c.file == "" || p.path(c.file)
	case "Grep":
		return !p.login(c.path) && (c.path == "" || p.path(c.path))
	case "Bash":
		cmd := strings.TrimRight(c.command, "\n")
		return p.command(cmd, unwrap.Settings{QuoteArgs: true})
	case "PowerShell":
		return c.command == ""
	}
	return true
}

func read(payload []byte) (call, bool) {
	s := string(payload)
	if strings.ContainsRune(s, 0) {
		return call{}, false
	}
	docs, err := hookjson.Stream(s)
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return call{}, false
	}
	ok := true
	field := func(keys ...string) string {
		v, found := docs[0].Path(keys...)
		switch {
		case !found, v.Kind != hookjson.String && v.Kind != hookjson.Null:
			ok = false
		case strings.ContainsAny(v.Text, "\x00\x01"):
			ok = false
		}
		return v.Text
	}
	c := call{
		tool: field("tool_name"), file: field("tool_input", "file_path"),
		path: field("tool_input", "path"), command: field("tool_input", "command"),
	}
	field("tool_input", "glob")
	return c, ok && !strings.Contains(c.tool, "\n")
}
