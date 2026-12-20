package guardprompt

import (
	"errors"
	"regexp"
	"slices"
	"strings"
)

var (
	ruleSyntax = regexp.MustCompile(`(?i)\b(matchers?|allow|PreToolUse|PostToolUse|SessionStart|SessionEnd)\b|\bhooks/[^\s/]+`)
	effort     = regexp.MustCompile(`(?i)\beffort\b`)
)

// LintMemory applies A.3 to the source note, never to the generated plan
// (which must name enforcers). The caller supplies hook names and the names
// actually tagged [enforced: ...] in the repository's rules.
func LintMemory(body string, hooks, enforced []string) error {
	names := slices.Concat(hooks, enforced)
	for line := range strings.SplitSeq(body, "\n") {
		if pointer, ok := strings.CutPrefix(line, "Enforced by "); ok {
			name, reason, found := strings.Cut(pointer, ": ")
			if !found || name == "" || strings.TrimSpace(reason) == "" || !slices.Contains(enforced, name) {
				return errors.New("invalid enforcement pointer")
			}
			line = reason
		}
		if ruleSyntax.MatchString(line) {
			return errors.New("enforcement syntax in memory")
		}
		for _, name := range names {
			if name != "" && strings.Contains(line, name) {
				return errors.New("hook name in memory")
			}
		}
	}
	return nil
}

// LintUICopy takes only rendered labels and catalog messages. Configuration
// fields, prompt data and repository dispatch rules are outside B.7.
func LintUICopy(messages ...string) error {
	for _, message := range messages {
		if effort.MatchString(message) {
			return errors.New("use Depth in UI copy")
		}
	}
	return nil
}
