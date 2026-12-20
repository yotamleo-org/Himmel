package memory

import (
	"reflect"
	"slices"
	"strings"
	"testing"

	"himmel/controlplane/internal/memory/classify"
)

func TestIndex(t *testing.T) {
	global := Store{Scope: Global, Path: "root/global", Files: map[string]string{
		"shared.md": "global", "both.md": "context", "only.md": "---\nkind: fact\n---\nA fact",
		"MEMORY.md": "index", "backup.md.bak": "ignore", "sub/nested.md": "ignore", ".md": "ignore",
	}}
	repo := Store{Scope: Repo, Path: "project/memory", Key: "repo", Harness: "claude", Files: map[string]string{
		"shared.md": "repo", "both.md": "---\nkind: quirk\n---\nNever think",
	}}
	builtin := Store{Scope: Profile, Key: "builtin:design", Path: "root", Files: map[string]string{
		"shared.md": "---\r\nkind: 'lesson'\r\ndescription: Never push to main\r\n---\r\nNever merge without CI.\r\n",
	}}
	custom := Store{Scope: Profile, Key: "custom:design", Path: "root", Files: map[string]string{"shared.md": "custom"}}
	idx, err := BuildIndex(custom, repo, builtin, global)
	if err != nil || len(idx) != 7 {
		t.Fatalf("index: %v %v", idx, err)
	}
	reverse, err := BuildIndex(global, builtin, repo, custom)
	if err != nil || !reflect.DeepEqual(reverse, idx) {
		t.Fatalf("unstable index: %v %v", reverse, err)
	}
	got := idx.Resolve("repo", "builtin:design")
	if len(got) != 3 || got[0].ID != "project/memory#both" || got[0].Harness != "claude" || got[0].Classification.Class != classify.Unenforceable || got[1].Kind != "fact" {
		t.Fatalf("union: %+v", got)
	}
	e := got[2]
	if e.ID != "root/profile/builtin/design#shared" || e.Body != "Never merge without CI.\r\n" || e.Kind != "lesson" || !slices.Equal(e.Classification.Suggestions, []int{0}) {
		t.Fatalf("profile: %+v", e)
	}
	for _, tc := range []struct{ repo, profile, want string }{
		{"other", "", "global"}, {"repo", "", "repo"}, {"repo", "design", "repo"}, {"other", "custom:design", "custom"}, {"repo", "custom:design", "custom"},
	} {
		t.Run(tc.repo+"-"+tc.profile, func(t *testing.T) {
			if entries := idx.Resolve(tc.repo, tc.profile); len(entries) != 3 || entries[2].Body != tc.want {
				t.Fatalf("got %+v", entries)
			}
		})
	}
	delete(repo.Files, "both.md")
	rebuilt, err := BuildIndex(repo, global)
	if err != nil || rebuilt.Resolve("repo", "")[0].Body != "context" || idx.Resolve("repo", "")[0].Kind != "quirk" {
		t.Fatal("stale or shared snapshot")
	}
}

func TestSameScope(t *testing.T) {
	a := Store{Scope: Repo, Key: "app", Path: "a", Files: map[string]string{"x.md": "---\nkind: lesson\n"}}
	b := Store{Scope: Repo, Key: "app", Path: "b", Files: map[string]string{"x.md": "other"}}
	idx, err := BuildIndex(b, a)
	if err != nil {
		t.Fatal(err)
	}
	got := idx.Resolve("app", "")
	if len(got) != 1 || got[0].ID != "a#x" || got[0].Body != a.Files["x.md"] || got[0].Kind != "" {
		t.Fatalf("same scope or unclosed frontmatter: %+v", got)
	}
}

func TestInvalidStore(t *testing.T) {
	for _, key := range []string{"design", "builtin:claude:design", "profile:x", "custom:", "builtin:..", "custom:a/b", "custom:a\\b"} {
		if _, err := BuildIndex(Store{Scope: Profile, Key: key}); err == nil {
			t.Errorf("accepted profile %q", key)
		}
	}
	store := Store{Scope: Global, Path: "global", Files: map[string]string{"x.md": "note"}}
	if _, err := BuildIndex(store, store); err == nil {
		t.Error("accepted duplicate ID")
	}
	if _, err := BuildIndex(Store{Scope: "station"}); err == nil {
		t.Error("accepted non-memory scope")
	}
}

func FuzzNote(f *testing.F) {
	f.Add("---\nkind: convention\n---\nNever merge without review.")
	f.Add("---\r\nkind: preference\r\n")
	f.Add("")
	f.Fuzz(func(t *testing.T, raw string) {
		kind, body := parseNote(raw)
		if !strings.HasSuffix(raw, body) {
			t.Fatal("changed body bytes")
		}
		if k, b := parseNote("---\nkind: preference\n---\n" + raw); k != "preference" || b != raw {
			t.Fatalf("bad round trip: %q, %q", kind, body)
		}
	})
}
