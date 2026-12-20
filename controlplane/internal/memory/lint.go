package memory

import (
	"maps"
	"slices"

	"himmel/controlplane/internal/memory/guardprompt"
)

// Finding codes.
const (
	InvalidKind      = "invalid_kind"
	MissingKey       = "missing_key"
	DuplicateID      = "duplicate_id"
	BadHandoff       = "bad_handoff"
	ForbiddenMatcher = "forbidden_matcher"
)

type Finding struct {
	ID     string `json:"id"`
	Code   string `json:"code"`
	Detail string `json:"detail"`
}

// Lint checks each note. enforced holds the names tagged [enforced: <name>] in
// the repository's rule files; only those may follow "Enforced by".
func Lint(enforced []string, stores ...Store) ([]Finding, error) {
	rules, err := loadRules(rulesJSON)
	if err != nil {
		return nil, err
	}
	var found []Finding
	seen := make(map[string]bool)
	for _, store := range stores {
		folder, err := storeFolder(store)
		if err != nil {
			return nil, err
		}
		for _, file := range slices.Sorted(maps.Keys(store.Files)) {
			slug, ok := noteSlug(file)
			if !ok {
				continue
			}
			id := folder + "#" + slug
			add := func(code, detail string) { found = append(found, Finding{id, code, detail}) }
			if seen[id] {
				add(DuplicateID, "two notes share this id")
			}
			seen[id] = true
			fields, body := parseFrontmatter(store.Files[file])
			for _, key := range rules.Required {
				if fields[key].value == "" {
					add(MissingKey, key)
				}
			}
			if kind := fields["kind"].value; kind != "" && !slices.Contains(rules.Kinds, kind) {
				add(InvalidKind, kind)
			}
			if _, err := parseHandoff(rules, fields); err != nil {
				add(BadHandoff, err.Error())
			}
			if err := guardprompt.LintMemory(fields["description"].value+"\n"+body, nil, enforced); err != nil {
				add(ForbiddenMatcher, err.Error())
			}
		}
	}
	return found, nil
}
