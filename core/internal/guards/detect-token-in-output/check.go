// Package tokenoutput answers only when the script cannot find a token
// prefix. Bash classifies candidates and handles all reporting and alerts.
package tokenoutput

import (
	"bytes"
	"regexp"
	"unicode/utf8"

	"himmel/core/internal/guards"
)

var candidatePrefix = regexp.MustCompile(`(?i:gh[opusr]_|github_pat_|AIzaSy|ya29\.)`)

// Check reads the raw payload, as the Bash prefilter does.
func Check(input guards.Input) (guards.Decision, error) {
	if bytes.IndexFunc(input.Payload, func(r rune) bool { return r == 0 || r >= utf8.RuneSelf }) >= 0 ||
		candidatePrefix.Match(input.Payload) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	return guards.Decision{}, nil
}
