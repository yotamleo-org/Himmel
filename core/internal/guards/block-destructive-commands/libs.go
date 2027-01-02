package destructive

import (
	"os"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

type libraries struct {
	warning string
	unwrap  string
	grammar string

	switchWords []string
	switchRepos []string
}

func librariesOf(input guards.Input) libraries {
	script := input.Script
	if script == "" {
		script = input.Root + "/scripts/hooks/block-destructive-commands.sh"
	}
	cut, dir, unwrapLib := script, ".", "lib/guard-unwrap.sh"
	if i := strings.LastIndexByte(script, '/'); i >= 0 {
		cut, dir = script[:i], script[:i]
		unwrapLib = dir + "/lib/guard-unwrap.sh"
	}
	var l libraries
	l.switchWords, l.switchRepos = switchNames(input.Dir, script)
	if !loads(input.Dir, cut+"/lib/hook-jq.sh") {
		l.warning = "block-destructive-commands.sh: lib/hook-jq.sh missing; jq loads the user library\n"
	}
	tokenizer := strings.TrimSuffix(unwrapLib, "guard-unwrap.sh") + "shell-tokenize.sh"
	if !loads(input.Dir, unwrapLib) || !loads(input.Dir, tokenizer) {
		l.unwrap = name + "cannot load " + unwrapLib + " - failing closed\n"
	}
	if !loads(input.Dir, dir+"/../guardrails/lib.sh") {
		l.grammar = name + "cannot source guardrails/lib.sh — refusing to evaluate\n"
	}
	return l
}

// switchNames reads from the script the capitalised words and the repositories
// that its CI switch takes, so that they are named in one place. A nil list
// means that the script does not have the expected lines.
func switchNames(dir, script string) (words, repos []string) {
	if !strings.HasPrefix(script, "/") {
		script = dir + "/" + script
	}
	raw, err := os.ReadFile(script)
	if err != nil {
		return nil, nil
	}
	_, body, _ := strings.Cut(string(raw), "\n_gh_cigcp() {\n")
	body, _, _ = strings.Cut(body, "\n}\n")
	patterns := func(from string) []string {
		_, rest, found := strings.Cut(body, from)
		list, _, ended := strings.Cut(rest, ") ;;")
		list = strings.TrimSpace(list)
		if !found || !ended || list == "" || strings.ContainsAny(list, " \n") {
			return nil
		}
		return strings.Split(list, "|")
	}
	return patterns("*[A-Z]*)\n                case \"$w\" in\n"), patterns(`case "$repo" in `)
}

// switchedOff says whether the user's own settings turn this check off.
func switchedOff(input guards.Input) bool {
	home, _ := shell.Lookup(input.Env, "HOME")
	path := home + "/.himmel/config.json"
	if !strings.HasPrefix(path, "/") {
		path = input.Dir + "/" + path
	}
	if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() {
		return false
	}
	raw, err := os.ReadFile(path)
	if err != nil || !strings.Contains(string(raw), `"destructive_check"`) {
		return false
	}
	docs, err := hookjson.Stream(string(raw))
	if err != nil || len(docs) != 1 {
		return false
	}
	v, _ := docs[0].Path("policy", "destructive_check")
	return v.Kind == hookjson.String && v.Text == "off"
}

func loads(dir, path string) bool {
	if !strings.HasPrefix(path, "/") {
		path = dir + "/" + path
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	return err == nil && !info.IsDir()
}
