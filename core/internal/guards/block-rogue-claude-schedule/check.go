// Package rogueschedule skips the Bash workflow check when the command does
// not name Claude. Bash checks scheduler syntax and policy for other calls.
package rogueschedule

import (
	"strings"
	"unicode/utf8"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

func Check(input guards.Input) (guards.Decision, error) {
	for _, tool := range []string{"jq", "tr"} {
		if _, err := guards.LookPath(input, tool); err != nil {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	call, ok := input.Call()
	if !ok || call.Tool != "Bash" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if strings.ContainsFunc(command.Text, func(r rune) bool { return r >= utf8.RuneSelf }) {
		return guards.Decision{}, guards.ErrNoAnswer
	}

	if strings.Contains(strings.ToLower(command.Text), "claude") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
