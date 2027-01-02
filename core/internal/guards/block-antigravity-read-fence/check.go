// Package agyfence answers for scripts/hooks/block-antigravity-read-fence.sh
// when the call can't touch what the script protects. It refuses nothing: the
// script decides about every other call.
package agyfence

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/pathfence"
	"himmel/core/internal/shell"
)

const (
	name        = "block-antigravity-read-fence: "
	maxParents  = 20
	readAllowed = 4
)

// Every path and word the script refuses by name has one of these in it.
var protected = []string{"gemini", "antigravity"}

func Check(input guards.Input) (d guards.Decision, err error) {
	defer guards.Recover(name, &d, &err)
	if !plain(input) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}

func plain(input guards.Input) bool {
	for _, program := range []string{"jq", "python3"} {
		if _, err := guards.LookPath(input, program); err != nil {
			return false
		}
	}
	call, ok := input.Call()
	if !ok || call.Tool == "" || call.Doc.Fields["toolCall"].Kind != hookjson.Null {
		return false
	}
	args := call.Doc.Fields["tool_input"]
	if args.Kind != hookjson.Object && args.Kind != hookjson.Null {
		return false
	}
	loc := shell.LocaleFrom(input.Env)
	for _, v := range []hookjson.Value{
		call.Doc.Fields["cwd"], call.Doc.Fields["artifactDirectoryPath"],
		args.Fields["file_path"], args.Fields["command"], args.Fields["Uri"],
	} {
		if v.Kind != hookjson.String && v.Kind != hookjson.Null || strings.ContainsAny(v.Text, "\x00\r") || loc.Unsure(v.Text) {
			return false
		}
	}
	cwd := call.Doc.Fields["cwd"].Text
	switch call.Tool {
	case "Read":
		return plainRead(input, cwd, args.Fields["file_path"].Text)
	case "Bash":
		return plainCommand(cwd, args.Fields["command"].Text)
	}
	return false
}

func names(text string) bool {
	text = strings.ToLower(text)
	for _, word := range protected {
		if strings.Contains(text, word) {
			return true
		}
	}
	return false
}

// plainCommand counts "..", because the script refuses a path with too many.
func plainCommand(cwd, command string) bool {
	if cwd != "" {
		if !filepath.IsAbs(cwd) || strings.Contains(cwd, "\n") {
			return false
		}
		if real, err := pathfence.Resolve("/", cwd, true); err != nil || names(real) {
			return false
		}
	}
	bare := strings.NewReplacer("'", "", `"`, "", `\`, "").Replace(command)
	return !names(bare) && strings.Count(bare, "..") <= maxParents
}

// plainRead takes a regular file without a link on the way. The script lets
// each known corpus through, so it refuses such a file only when its
// classifier can't read a list, a marker or the file that configures the vault.
func plainRead(input guards.Input, cwd, path string) bool {
	if path == "" || strings.HasPrefix(path, "~") || strings.ContainsAny(path+cwd, "\n\\\"'`") {
		return false
	}
	file, err := pathfence.Lexical(cwd, path)
	if err != nil || names(file) || !filepath.IsAbs(path) && cwd+"/"+path != file || filepath.IsAbs(path) && path != file {
		return false
	}
	if real, err := pathfence.Resolve("/", file, true); err != nil || real != file {
		return false
	}
	if info, err := os.Lstat(file); err != nil || !info.Mode().IsRegular() {
		return false
	}
	for dir := filepath.Dir(file); ; dir = filepath.Dir(dir) {
		if !missing(dir + "/.graphify-corpus") {
			return false
		}
		if dir == "/" {
			break
		}
	}
	return listsRead(input.Env) && vaultFileRead(input)
}

// direct says that no ".." of the path can lead through a link.
func direct(path string) bool {
	return filepath.IsAbs(path) && filepath.Clean(path) == path
}

func missing(path string) bool {
	_, err := os.Lstat(path)
	return os.IsNotExist(err)
}

func listsRead(env []string) bool {
	home, _ := shell.Lookup(env, "HOME")
	dir, _ := shell.Lookup(env, "CLAUDE_GLM_CONFIG_DIR")
	if dir == "" {
		dir = home + "/.config/claude-glm"
	}
	if !direct(home) || !direct(dir) {
		return false
	}
	for _, list := range []string{"phi-roots", "egress-denylist"} {
		path := dir + "/" + list
		if missing(path) {
			if !absent(dir) {
				return false
			}
			continue
		}
		if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() || syscall.Access(path, readAllowed) != nil {
			return false
		}
	}
	return true
}

// absent says that a file below dir is truly not there: the nearest part of
// dir that exists is a folder and no broken link.
func absent(dir string) bool {
	for dir != "/" && missing(dir) {
		dir = filepath.Dir(dir)
	}
	_, err := os.Stat(dir + "/.")
	return err == nil
}

// vaultFileRead looks at each place where the script may find its .env. It
// asks only whether the file can be read, and reads nothing of it.
func vaultFileRead(input guards.Input) bool {
	home, _ := shell.Lookup(input.Env, "HOME")
	cache, _ := shell.Lookup(input.Env, "HIMMELCTL_CACHE_DIR")
	if cache == "" {
		cache = home + "/.claude/himmel"
	}
	if !direct(cache) || !direct(input.Root) {
		return false
	}
	if real, err := pathfence.Resolve("/", input.Dir, true); err != nil || real != input.Dir {
		return false
	}
	places := []string{cache, input.Root}
	found := false
	for dir := input.Dir; ; dir = filepath.Dir(dir) {
		places = append(places, dir)
		if !found && !missing(dir+"/.git") {
			common, err := pathfence.GitCommonDir(dir)
			if err != nil {
				return false
			}
			places, found = append(places, filepath.Dir(common)), true
		}
		if dir == "/" {
			break
		}
	}
	for _, dir := range places {
		if path := dir + "/.env"; !missing(path) && syscall.Access(path, readAllowed) != nil {
			return false
		}
	}
	return true
}
