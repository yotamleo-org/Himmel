// Package envprefix answers as scripts/hooks/block-chokepoint-env-prefix.sh.
package envprefix

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const (
	scriptPath = "scripts/hooks/block-chokepoint-env-prefix.sh"
	maxNames   = 250
)

type chokepoint struct {
	base  string
	seams []string
}

/** Check allows a call only where the script surely exits 0 and writes nothing; every other call is guards.ErrNoAnswer. */
func Check(in guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("block-chokepoint-env-prefix: ", &d, &err)
	if !allows(in) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}

func allows(in guards.Input) bool {
	if v, _ := shell.Lookup(in.Env, "ENV_PREFIX_GUARD_OK"); v == "1" {
		return true
	}
	if startupState(in.Env) {
		return false
	}
	script := in.Script
	if script == "" {
		script = filepath.Join(in.Root, scriptPath)
	}
	hooks := filepath.Dir(script)
	if !regular(filepath.Join(hooks, "lib/hook-jq.sh")) {
		return false
	}
	if _, err := guards.LookPath(in, "jq"); err != nil {
		return false
	}
	if len(in.Payload) == 0 {
		return true
	}
	tool, cmd, ok := call(in.Payload)
	if !ok {
		return false
	}
	if tool != "Bash" && tool != "PowerShell" && tool != "" {
		return true
	}
	registry, _ := shell.Lookup(in.Env, "CHOKEPOINT_REGISTRY")
	if registry == "" {
		registry = hooks + "/../chokepoints.json"
	} else if !filepath.IsAbs(registry) {
		registry = in.Dir + "/" + registry
	}
	points, ok := load(registry)
	if !ok {
		return false
	}
	return len(points) == 0 || passes(cmd, points)
}

func startupState(env []string) bool {
	for _, entry := range env {
		name, _, _ := strings.Cut(entry, "=")
		if name == "BASH_ENV" || name == "SHELLOPTS" || name == "BASHOPTS" || strings.HasPrefix(name, "BASH_FUNC_") {
			return true
		}
	}
	return false
}

func regular(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

func call(payload []byte) (tool, cmd string, ok bool) {
	if !utf8.Valid(payload) || slices.Contains(payload, 0) {
		return "", "", false
	}
	docs, err := hookjson.Stream(string(payload))
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return "", "", false
	}
	name := docs[0].Fields["tool_name"]
	if name.Kind != hookjson.String && name.Truthy() {
		return "", "", false
	}
	input := docs[0].Fields["tool_input"]
	if input.Truthy() && input.Kind != hookjson.Object {
		return "", "", false
	}
	value := input.Fields["command"]
	if value.Kind == hookjson.Null {
		value = input.Fields["cmd"]
		if !value.Truthy() {
			value = hookjson.Value{Kind: hookjson.String}
		}
	}
	if value.Kind != hookjson.String {
		return "", "", false
	}
	tool, cmd = name.Text, strings.TrimRight(value.Text, "\n")
	if strings.ContainsAny(tool, "\n\x00") || strings.ContainsRune(cmd, 0) {
		return "", "", false
	}
	return strings.TrimSuffix(tool, "\r"), cmd, true
}

var (
	pathWord = regexp.MustCompile(`^[A-Za-z0-9_./+-]+$`)
	seamWord = regexp.MustCompile(`^[A-Za-z0-9_]+$`)
)

func load(path string) ([]chokepoint, bool) {
	if !regular(path) {
		return nil, false
	}
	raw, err := os.ReadFile(path)
	if err != nil || !utf8.Valid(raw) {
		return nil, false
	}
	docs, err := hookjson.Stream(string(raw))
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return nil, false
	}
	var out []chokepoint
	for _, key := range docs[0].Keys {
		entry := docs[0].Fields[key]
		if !pathWord.MatchString(key) || entry.Kind != hookjson.Object {
			return nil, false
		}
		point := chokepoint{base: key[strings.LastIndexByte(key, '/')+1:]}
		list := entry.Fields["seam_env_vars"]
		if list.Truthy() && list.Kind != hookjson.Array {
			return nil, false
		}
		for _, item := range list.Items {
			if item.Kind != hookjson.String || !seamWord.MatchString(item.Text) {
				return nil, false
			}
			point.seams = append(point.seams, item.Text)
		}
		out = append(out, point)
	}
	return out, true
}
