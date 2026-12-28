// Package tailpipe answers as scripts/hooks/block-tail-pipe-on-gates.sh.
package tailpipe

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/guards/unwrap"
	"himmel/core/internal/shell"
)

const (
	scriptPath  = "scripts/hooks/block-tail-pipe-on-gates.sh"
	lengthBound = 16000
	maxNesting  = 30
	maxChildren = 64
)

var (
	plainStatement = regexp.MustCompile(`^[A-Za-z0-9_./ =-]*$`)
	ansiEscape     = regexp.MustCompile(`\$'[^']*\\`)
	continuations  = strings.NewReplacer("\\\n", "")
	unquoted       = strings.NewReplacer(`'`, "", `"`, "", `\`, "")
	gateNames      = []string{"clear-review-marker.sh", "run-shell-tests.sh", "check-ci.sh", "merge-on-green.sh", "pr-merge.sh"}
)

type proof struct {
	locale   shell.Locale
	children int
}

/** Check allows a call only where the script surely exits 0 and writes nothing; every other call is guards.ErrNoAnswer. */
func Check(in guards.Input) (d guards.Decision, err error) {
	defer guards.Recover("block-tail-pipe-on-gates: ", &d, &err)
	if !allows(in) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}

func allows(in guards.Input) bool {
	for _, entry := range in.Env {
		name, _, _ := strings.Cut(entry, "=")
		if name == "BASH_ENV" || name == "SHELLOPTS" || name == "BASHOPTS" || strings.HasPrefix(name, "BASH_FUNC_") {
			return false
		}
	}
	script := in.Script
	if script == "" {
		script = filepath.Join(in.Root, scriptPath)
	}
	lib := filepath.Join(filepath.Dir(script), "lib")
	if !regular(filepath.Join(lib, "hook-jq.sh")) || !regular(filepath.Join(lib, "guard-unwrap.sh")) || !regular(filepath.Join(lib, "shell-tokenize.sh")) {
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
	if tool != "Bash" || cmd == "" {
		return true
	}
	p := proof{locale: shell.LocaleFrom(in.Env)}
	return p.command(cmd, unwrap.SettingsFrom(in.Env))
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
	if input.Kind != hookjson.Null && input.Kind != hookjson.Object {
		return "", "", false
	}
	value := input.Fields["command"]
	if value.Truthy() && value.Kind != hookjson.String {
		return "", "", false
	}
	tool, cmd = name.Text, strings.TrimRight(value.Text, "\n")
	if strings.ContainsAny(tool, "\n\x00") || strings.ContainsRune(cmd, 0) {
		return "", "", false
	}
	return strings.TrimSuffix(tool, "\r"), cmd, true
}

func (p *proof) command(cmd string, set unwrap.Settings) bool {
	cmd = strings.ReplaceAll(cmd, "\r", "")
	if p.locale.Unsure(cmd) {
		return false
	}
	res := unwrap.Run(p.locale, cmd, set, func(child string, next unwrap.Settings) (bool, string) {
		p.children++
		return p.children > maxChildren || !p.command(strings.TrimRight(child, "\n"), next), ""
	})
	if res.Refused {
		return false
	}
	if len(cmd) > lengthBound {
		return utf8.RuneCountInString(cmd) > lengthBound
	}
	text := continuations.Replace(cmd)
	bare := unquoted.Replace(text)
	if strings.Contains(text, "$") || strings.Contains(text, "<<") {
		nesting := strings.Count(text, "$(") + strings.Count(text, "${") + strings.Count(text, "`") + strings.Count(text, "<<")
		if nesting > maxNesting || ansiEscape.MatchString(text) || reaches(bare, "env") {
			return false
		}
	}
	if gate(bare) {
		return plainStatement.MatchString(cmd)
	}
	split := strings.Contains(bare, "|") && reaches(bare, "env") && (reaches(bare, "-S") || reaches(bare, "--s") || bundledSplit.MatchString(bare))
	return !split
}

var bundledSplit = regexp.MustCompile(`-[iv0]+S`)

func gate(text string) bool {
	if !reaches(text, "scripts/") {
		return false
	}
	return slices.ContainsFunc(gateNames, func(name string) bool { return reaches(text, name) }) ||
		reaches(text, "test-") && reaches(text, ".sh")
}

// reaches says that pattern can be read in text, leaving out only runs that start where an expansion can start or end.
func reaches(text, pattern string) bool {
	var adjacent, skipping uint64
	for i := range len(text) {
		c := text[i]
		from := adjacent | skipping | 1
		var next uint64
		for j := range len(pattern) {
			if from&(1<<j) != 0 && pattern[j] == c {
				next |= 1 << (j + 1)
			}
		}
		if c == '$' || c == '`' || c == '}' || c == '<' {
			skipping |= adjacent
		}
		adjacent = next
		if adjacent&(1<<len(pattern)) != 0 {
			return true
		}
	}
	return false
}
