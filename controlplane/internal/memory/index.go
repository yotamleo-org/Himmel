// Package memory builds an ephemeral index from supplied folder snapshots.
// Scan reads folders it is given; discovery, watching and delivery are outside.
package memory

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"himmel/controlplane/internal/memory/classify"
	"himmel/controlplane/internal/memory/guardprompt"
)

type Scope string

const (
	Global  Scope = "global"
	Repo    Scope = "repo"
	Profile Scope = "profile"
)

// Store holds direct child filenames and their original contents. For Profile,
// Path is the memory root and Key is the harness-independent profile identity.
// For Repo, Path is the existing folder and Key identifies its repository.
type Store struct {
	Scope              Scope
	Path, Key, Harness string
	Files              map[string]string
}

type Entry struct {
	ID, Slug, Kind, Body string
	Description          string
	Scope                Scope
	Key, Harness         string
	Classification       classify.Result
}

// Index retains shadowed entries, keyed by <store path>#<slug>.
type Index map[string]Entry

func BuildIndex(stores ...Store) (Index, error) {
	idx := make(Index)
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
			if _, exists := idx[id]; exists {
				return nil, fmt.Errorf("duplicate memory %q", id)
			}
			fields, body := parseFrontmatter(store.Files[file])
			idx[id] = Entry{
				ID: id, Slug: slug, Kind: fields["kind"].value, Body: body,
				Description: fields["description"].value,
				Scope:       store.Scope, Key: store.Key, Harness: store.Harness,
				Classification: classify.Classify(body),
			}
		}
	}
	return idx, nil
}

// storeFolder is the folder that holds a store's notes and prefixes their ids.
func storeFolder(store Store) (string, error) {
	switch store.Scope {
	case Profile:
		return guardprompt.ProfileFolder(store.Path, store.Key)
	case Global, Repo:
		return store.Path, nil
	}
	return "", fmt.Errorf("invalid scope %q", store.Scope)
}

func noteSlug(file string) (string, bool) {
	slug, ok := strings.CutSuffix(file, ".md")
	return slug, ok && slug != "" && file != "MEMORY.md" && !strings.ContainsAny(file, "/\\")
}

// Resolve returns the union for one launch, ordered by slug. Same-scope
// collisions use the first store path lexically, independent of scan order.
func (idx Index) Resolve(repo, profile string) []Entry {
	priority := map[Scope]int{Global: 1, Repo: 2, Profile: 3}
	bySlug := make(map[string]Entry)
	for _, e := range idx {
		if (e.Scope == Repo && e.Key != repo) || (e.Scope == Profile && e.Key != profile) {
			continue
		}
		old := bySlug[e.Slug]
		if priority[e.Scope] > priority[old.Scope] || (e.Scope == old.Scope && e.ID < old.ID) {
			bySlug[e.Slug] = e
		}
	}
	entries := make([]Entry, 0, len(bySlug))
	for _, slug := range slices.Sorted(maps.Keys(bySlug)) {
		entries = append(entries, bySlug[slug])
	}
	return entries
}

// Read only a top-level kind scalar. Preserve body bytes, including CRLF.
func parseNote(raw string) (kind, body string) {
	fields, body := parseFrontmatter(raw)
	return fields["kind"].value, body
}
