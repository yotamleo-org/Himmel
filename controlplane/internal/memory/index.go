// Package memory builds an ephemeral index from supplied folder snapshots.
// Discovery, file watching and delivery are outside the index.
package memory

import (
	"fmt"
	"maps"
	"path"
	"slices"
	"strings"

	"himmel/controlplane/internal/memory/classify"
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
	Scope                Scope
	Key, Harness         string
	Classification       classify.Result
}

// Index retains shadowed entries, keyed by <store path>#<slug>.
type Index map[string]Entry

func BuildIndex(stores ...Store) (Index, error) {
	idx := make(Index)
	for _, store := range stores {
		folder := store.Path
		switch store.Scope {
		case Profile:
			family, name, _ := strings.Cut(store.Key, ":")
			if (family != "builtin" && family != "custom") || name == "" || name == "." || name == ".." || strings.ContainsAny(name, "/\\:") {
				return nil, fmt.Errorf("invalid profile identity %q", store.Key)
			}
			folder = path.Join(folder, "profile", family, name)
		case Global, Repo:
		default:
			return nil, fmt.Errorf("invalid scope %q", store.Scope)
		}
		for _, file := range slices.Sorted(maps.Keys(store.Files)) {
			slug, ok := strings.CutSuffix(file, ".md")
			if !ok || slug == "" || file == "MEMORY.md" || strings.ContainsAny(file, "/\\") {
				continue
			}
			id := folder + "#" + slug
			if _, exists := idx[id]; exists {
				return nil, fmt.Errorf("duplicate memory %q", id)
			}
			kind, body := parseNote(store.Files[file])
			idx[id] = Entry{
				ID: id, Slug: slug, Kind: kind, Body: body,
				Scope: store.Scope, Key: store.Key, Harness: store.Harness,
				Classification: classify.Classify(body),
			}
		}
	}
	return idx, nil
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
// An unclosed header is prose, not a reason to discard a note.
func parseNote(raw string) (kind, body string) {
	first, rest, _ := strings.Cut(raw, "\n")
	if strings.TrimSuffix(first, "\r") == "---" {
		for rest != "" {
			var line string
			line, rest, _ = strings.Cut(rest, "\n")
			if strings.TrimSuffix(line, "\r") == "---" {
				return kind, rest
			}
			if value, ok := strings.CutPrefix(line, "kind:"); ok {
				kind = strings.Trim(strings.TrimSpace(value), "'\"")
			}
		}
	}
	return "", raw
}
