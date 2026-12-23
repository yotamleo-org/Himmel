package memory

import (
	"fmt"
	"strings"

	"himmel/controlplane/internal/memory/guardprompt"
)

// Render returns the budgeted index of one profile's notes, one line per note
// in slug order, with its size estimate (A.3).
func Render(identity string, stores ...Store) (string, guardprompt.Estimate, error) {
	idx, err := BuildIndex(stores...)
	if err != nil {
		return "", guardprompt.Estimate{}, err
	}
	var b strings.Builder
	for _, e := range idx.Resolve("", identity) {
		if e.Scope != Profile {
			continue
		}
		summary := e.Description
		if summary == "" {
			summary, _, _ = strings.Cut(strings.TrimSpace(e.Body), "\n")
		}
		name := e.Slug
		if e.Kind != "" {
			name += " (" + e.Kind + ")"
		}
		fmt.Fprintf(&b, "- %s: %s\n", name, strings.TrimSpace(strings.TrimLeft(summary, "#")))
	}
	return guardprompt.RenderEstimate(identity, b.String())
}
