// Package gitstash answers for commands that do not name a stash verb.
// The Bash guard handles all possible stash operations.
package gitstash

import (
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

var strip = strings.NewReplacer("'", "", `"`, "", `\`, "", "\n", ";", "\r", ";")

func Check(input guards.Input) (guards.Decision, error) {
	for _, tool := range []string{"jq", "tr"} {
		if _, err := guards.LookPath(input, tool); err != nil {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	call, ok := input.Call()
	if !ok || (call.Tool != "Bash" && call.Tool != "PowerShell") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	args := call.Doc.Fields["tool_input"]
	command := args.Fields["command"]
	if command.Kind == hookjson.Null {
		command = args.Fields["cmd"]
	}
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}

	line := command.Text
	if strings.Contains(line, "rtk") || strings.ContainsAny(line, "$`\v\f") ||
		strings.ContainsFunc(line, func(r rune) bool { return r >= utf8.RuneSelf }) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	bare := strip.Replace(strings.ToLower(strings.ReplaceAll(line, "\\\n", "")))
	if strings.Contains(bare, "stash") || strings.Contains(bare, "update-ref") || strings.Contains(bare, "symbolic-ref") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
