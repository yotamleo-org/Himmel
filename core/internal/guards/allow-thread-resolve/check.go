// Package threadresolve answers only for calls the Bash thread resolver
// excludes before checking repository identity or granting permission.
package threadresolve

import (
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

const cli = "plugins/himmel-gh/lib/thread-resolve-action-cli.mjs"

// Check strips trailing line feeds from the command as Bash substitution does.
func Check(input guards.Input) (guards.Decision, error) {
	call, ok := input.Call()
	if !ok {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}

	line := strings.TrimRight(command.Text, "\n")
	if !strings.HasPrefix(line, "node ") || !strings.Contains(line, cli) ||
		strings.ContainsAny(line, "\n\r") || strings.Contains(line, "..") {
		return guards.Decision{}, nil
	}
	return guards.Decision{}, guards.ErrNoAnswer
}
