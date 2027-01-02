// Package wholedisk answers the original guard's early exit for commands
// that do not name a search or size-walk tool. Bash decides possible searches.
package wholedisk

import (
	"regexp"

	"himmel/core/internal/guards"
	"himmel/core/internal/guards/hookjson"
)

var searchTool = regexp.MustCompile(`(^|[^A-Za-z0-9_.-])(?i:find|gfind|bfs|fd|fdfind|rg|grep|egrep|fgrep|rgrep|ugrep|ug|du|ls|tree)([^A-Za-z0-9_.-]|$)`)

// Check covers the script's raw text prefilter, without resolving paths.
func Check(input guards.Input) (guards.Decision, error) {
	call, ok := input.Call()
	if !ok || call.Tool != "Bash" {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	command := call.Doc.Fields["tool_input"].Fields["command"]
	if command.Kind != hookjson.String && command.Kind != hookjson.Null {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if searchTool.MatchString(command.Text) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
