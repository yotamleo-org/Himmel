// Package agentnative answers only for a call whose raw text names none of the
// two outside services. The script decides about every other call.
package agentnative

import (
	"regexp"

	"himmel/core/internal/guards"
)

// An escape could hide a name, so the script does not let it pass either.
var named = regexp.MustCompile(`(?i:agent[-_]native|higgsfield)|\\u`)

// Check reads the raw payload, as the script's first test does.
func Check(input guards.Input) (guards.Decision, error) {
	if named.Match(input.Payload) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
