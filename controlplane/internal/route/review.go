package route

import (
	"fmt"
	"maps"
	"slices"
)

// needsOtherFamily: review and judge roles always need it; a policy can add a
// role but never remove one.
func needsOtherFamily(role string, c Chain) bool {
	return c.CrossFamily == "required" || slices.Contains(table.CrossFamilyRoles, role)
}

// otherFamily is the self-review check. An unknown family proves nothing.
func otherFamily(author, reviewer string) bool {
	return author != "" && reviewer != "" && author != reviewer
}

// ordered puts other-family steps first under "preferred".
func (e *Engine) ordered(q Request, c Chain) []Step {
	steps := slices.Clone(c.Steps)
	if c.CrossFamily != "preferred" || q.AuthorFamily == "" {
		return steps
	}
	rank := func(s Step) int {
		if m, ok := e.Providers.Model(s.Provider, s.Model); ok && otherFamily(q.AuthorFamily, m.Family) {
			return 0
		}
		return 1
	}
	slices.SortStableFunc(steps, func(a, b Step) int { return rank(a) - rank(b) })
	return steps
}

// Slot is one protected chain: a builder or chief class, or a review slot.
type Slot struct {
	Name  string
	Steps []Step
}

// ResilienceGaps lists the slots where removing one provider leaves too few
// model families, counting only steps a chain takes without being named.
func ResilienceGaps(slots []Slot, p Providers) []string {
	var gaps []string
	for _, slot := range slots {
		family := map[Step]string{}
		providers := map[string]bool{}
		for _, s := range slot.Steps {
			m, ok := p.Model(s.Provider, s.Model)
			if ok && s.Enabled && !s.NamedOnly && s.Kind != "claude_floor" {
				family[s], providers[s.Provider] = m.Family, true
			}
		}
		check := func(gone string) {
			left := map[string]bool{}
			for s, f := range family {
				if s.Provider != gone {
					left[f] = true
				}
			}
			if len(left) < table.MinFamilies {
				gaps = append(gaps, fmt.Sprintf("%s: without %q only %v remain", slot.Name, gone, slices.Sorted(maps.Keys(left))))
			}
		}
		check("")
		for _, provider := range slices.Sorted(maps.Keys(providers)) {
			check(provider)
		}
	}
	return gaps
}
