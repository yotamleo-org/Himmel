// Package rogueschedule skips the Bash workflow check when its input cannot
// name both a scheduler and Claude. Bash decides every possible match.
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

	// Bash also maps CR and LF to spaces, which cannot create these words.
	line := strings.ToLower(command.Text)
	if strings.Contains(line, "claude") &&
		(strings.Contains(line, "schtasks") || strings.Contains(line, "register-scheduled") ||
			strings.Contains(line, "crontab") || strings.Contains(line, "at")) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
