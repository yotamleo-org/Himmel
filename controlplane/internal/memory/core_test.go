package memory

import (
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"syscall"
	"testing"

	"himmel/controlplane/internal/memory/guardprompt"
)

func put(t *testing.T, file, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func link(t *testing.T, target, name string) {
	t.Helper()
	if err := os.Symlink(target, name); err != nil {
		t.Fatal(err)
	}
}

// snapshot records every path's mode, mtime and bytes without following links.
func snapshot(t *testing.T, root string) []string {
	t.Helper()
	var out []string
	err := filepath.WalkDir(root, func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		content := ""
		if d.Type().IsRegular() {
			b, err := os.ReadFile(name)
			if err != nil {
				return err
			}
			content = string(b)
		}
		out = append(out, name+"|"+info.Mode().String()+"|"+info.ModTime().String()+"|"+content)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func TestScanContainedAndReadOnly(t *testing.T) {
	tmp := t.TempDir()
	store := filepath.Join(tmp, "global")
	root := filepath.Join(tmp, "root")
	outside := filepath.Join(tmp, "outside.md")
	put(t, outside, "CANARY")
	put(t, filepath.Join(store, "ok.md"), "---\nkind: fact\n---\nbody\n")
	put(t, filepath.Join(store, "MEMORY.md"), "index")
	link(t, outside, filepath.Join(store, "absolute.md"))
	link(t, "../outside.md", filepath.Join(store, "relative.md"))
	link(t, "gone.md", filepath.Join(store, "broken.md"))
	link(t, "ok.md", filepath.Join(store, "inside.md"))
	if err := syscall.Mkfifo(filepath.Join(store, "pipe.md"), 0o600); err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(root, "profile", "custom", "other", "note.md"), "OTHER")
	put(t, filepath.Join(root, "profile", "builtin", "design", "own.md"), "---\nkind: fact\n---\nown\n")
	link(t, "../../custom/other/note.md", filepath.Join(root, "profile", "builtin", "design", "sibling.md"))
	link(t, "../custom/other", filepath.Join(root, "profile", "builtin", "merged"))

	before := snapshot(t, tmp)
	stores, rejected, err := Scan(
		Source{Scope: Global, Path: store},
		Source{Scope: Profile, Path: root, Key: "builtin:design"},
		Source{Scope: Profile, Path: root, Key: "builtin:merged"},
		Source{Scope: Profile, Path: root, Key: "builtin:absent"},
		Source{Scope: Global, Path: filepath.Join(tmp, "absent")},
	)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, r := range rejected {
		names = append(names, filepath.Base(r.Path))
	}
	if want := []string{"absolute.md", "broken.md", "pipe.md", "relative.md", "sibling.md", "merged"}; !slices.Equal(names, want) {
		t.Fatalf("rejected %v", names)
	}
	if len(stores[0].Files) != 2 || len(stores[1].Files) != 1 || len(stores[2].Files)+len(stores[3].Files)+len(stores[4].Files) != 0 {
		t.Fatalf("stores %v", stores)
	}
	for _, s := range stores {
		for _, body := range s.Files {
			if strings.Contains(body, "CANARY") || strings.Contains(body, "OTHER") {
				t.Fatal("read through a refused link")
			}
		}
	}
	if _, err := Lint(nil, stores...); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Render("builtin:design", stores...); err != nil {
		t.Fatal(err)
	}
	if after := snapshot(t, tmp); !slices.Equal(before, after) {
		t.Fatalf("scan, lint or render wrote:\n%v\n%v", before, after)
	}
	for _, key := range []string{"design", "builtin:claude:design", "a/launch/profile"} {
		if _, _, err := Scan(Source{Scope: Profile, Path: root, Key: key}); err == nil {
			t.Errorf("accepted profile key %q", key)
		}
	}
	if _, _, err := Scan(Source{Scope: Repo, Path: filepath.Join(tmp, "absent")}); err == nil {
		t.Error("accepted a missing repo folder")
	}
}

func TestScanNamesAnUnreadableNote(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads every file")
	}
	dir := t.TempDir()
	put(t, filepath.Join(dir, "locked.md"), "x")
	put(t, filepath.Join(dir, "open.md"), "y")
	if err := os.Chmod(filepath.Join(dir, "locked.md"), 0); err != nil {
		t.Fatal(err)
	}
	stores, rejected, err := Scan(Source{Scope: Global, Path: dir})
	if err != nil || len(rejected) != 1 || filepath.Base(rejected[0].Path) != "locked.md" || rejected[0].Reason != unreadable || stores[0].Files["open.md"] != "y" {
		t.Fatal(stores, rejected, err)
	}
}

func TestParseFrontmatter(t *testing.T) {
	fields, body := parseFrontmatter("---\r\nkind: 'fact'\r\nmetadata:\r\n  type: user\r\ndescription: >-\r\n  one\r\n  two: three\r\nguardrail: {state: dismissed, body_sha256: ab}\r\n---\r\nbody\r\n")
	if fields["kind"].value != "fact" || fields["metadata"].sub["type"] != "user" || fields["description"].value != "one two: three" ||
		fields["guardrail"].sub["state"] != "dismissed" || body != "body\r\n" {
		t.Fatalf("%+v %q", fields, body)
	}
	if fields, body := parseFrontmatter("---\nkind: fact\n"); fields != nil || body != "---\nkind: fact\n" {
		t.Fatal("unclosed header is not prose")
	}
}

func TestParseScalars(t *testing.T) {
	fields, _ := parseFrontmatter("---\nkind : fact  # why\ndescription: 'a\"\n---\n")
	if fields["kind"].value != "fact" || fields["description"].value != "'a\"" {
		t.Fatalf("%+v", fields)
	}
}

func TestLoadRules(t *testing.T) {
	rules, err := loadRules(rulesJSON)
	if err != nil || !reflect.DeepEqual(rules.Kinds, []string{"fact", "convention", "quirk", "preference", "lesson"}) {
		t.Fatal(rules, err)
	}
	if _, err := loadRules([]byte(string(rulesJSON) + "{}")); err == nil {
		t.Error("accepted data after the table")
	}
	lines := strings.Split(string(rulesJSON), "\n")
	for i := 1; i <= 4; i++ {
		bad := slices.Clone(lines)
		bad[i] = ""
		data := strings.ReplaceAll(strings.Join(bad, "\n"), ",\n\n}", "\n}")
		if _, err := loadRules([]byte(data)); err == nil {
			t.Errorf("accepted rules without line %d", i+1)
		}
	}
	for _, edit := range [][2]string{
		{`["kind"]`, `[]`}, {`["kind"]`, `[""]`}, {`"lesson"`, `""`},
		{`"dismissed": ["body_sha256"]`, `"dismissed": []`},
		{`"unresolved": ["ticket"]`, `"unresolved": []`},
		{`"unresolved": ["ticket"]`, `"unresolved": ["sent"]`},
		{`"required"`, `"extra": 1, "required"`},
	} {
		data := strings.Replace(string(rulesJSON), edit[0], edit[1], 1)
		if _, err := loadRules([]byte(data)); err == nil || data == string(rulesJSON) {
			t.Errorf("accepted %v", edit)
		}
	}
}

func TestLint(t *testing.T) {
	note := func(header, body string) string { return "---\n" + header + "\n---\n" + body + "\n" }
	digest := strings.Repeat("a", 64)
	store := Store{Scope: Global, Path: "g", Files: map[string]string{
		"clean.md":   note("kind: fact\nguardrail:\n  state: ticket\n  ticket: X-1\n  prompt_digest: "+digest+"\n  body_sha256: "+digest, "Enforced by no-push: covered"),
		"kind.md":    note("kind: rule", "x"),
		"missing.md": "no header",
		"state.md":   note("kind: fact\nguardrail: {state: done}", "x"),
		"field.md":   note("kind: fact\nguardrail: {state: dismissed}", "x"),
		"sha.md":     note("kind: fact\nguardrail: {state: dismissed, body_sha256: abc}", "x"),
		"scalar.md":  note("kind: fact\nguardrail: ticket", "x"),
		"matcher.md": note("kind: fact", "Add a PreToolUse matcher."),
		"allow.md":   note("kind: fact\ndescription: allow rm", "x"),
		"pointer.md": note("kind: fact", "Enforced by nothing: x"),
	}}
	found, err := Lint([]string{"no-push"}, store)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, f := range found {
		got = append(got, f.ID+" "+f.Code)
	}
	want := []string{
		"g#allow " + ForbiddenMatcher, "g#field " + BadHandoff, "g#kind " + InvalidKind, "g#matcher " + ForbiddenMatcher,
		"g#missing " + MissingKey, "g#pointer " + ForbiddenMatcher, "g#scalar " + BadHandoff, "g#sha " + BadHandoff, "g#state " + BadHandoff,
	}
	if !slices.Equal(got, want) {
		t.Fatalf("findings %v", got)
	}
	one := Store{Scope: Global, Path: "g", Files: map[string]string{"a.md": note("kind: fact", "x")}}
	if found, err := Lint(nil, one, one); err != nil || len(found) != 1 || found[0].Code != DuplicateID {
		t.Fatal(found, err)
	}
}

func TestHandoff(t *testing.T) {
	for _, move := range [][2]string{{"", "creating"}, {"", "dismissed"}, {"creating", ""}, {"creating", "ticket"}, {"creating", "unresolved"}, {"unresolved", "ticket"}, {"ticket", "creating"}} {
		if err := Transition(move[0], move[1]); err != nil {
			t.Error(err)
		}
	}
	for _, move := range [][2]string{{"", "ticket"}, {"unresolved", "creating"}, {"unresolved", ""}, {"ticket", "dismissed"}, {"bogus", "creating"}} {
		if Transition(move[0], move[1]) == nil {
			t.Error("allowed", move)
		}
	}
	const sum = "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881" // sha256("x")
	var empty *Handoff
	done := &Handoff{State: "ticket", BodySHA256: sum}
	if !empty.Open("x") || done.Open("x") || !done.Open("y") || (&Handoff{State: "unresolved"}).Open("y") {
		t.Fatal("open rule")
	}
	if (&Handoff{State: "dismissed", BodySHA256: strings.ToUpper(sum)}).Open("x") {
		t.Fatal("digest case re-opened a note")
	}
}

func TestRender(t *testing.T) {
	mine := Store{Scope: Profile, Path: "r", Key: "builtin:design", Harness: "antigravity", Files: map[string]string{
		"b.md": "---\nkind: fact\n---\n\n# Second\nrest", "a.md": "---\nkind: lesson\ndescription: First\n---\nbody",
	}}
	other := Store{Scope: Profile, Path: "r", Key: "custom:design", Files: map[string]string{"c.md": "no"}}
	global := Store{Scope: Global, Path: "g", Files: map[string]string{"d.md": "no"}}
	text, size, err := Render("builtin:design", other, mine, global)
	const want = "- a (lesson): First\n- b (fact): Second\n"
	if err != nil || text != want || size != (guardprompt.Estimate{Scope: "builtin:design", Bytes: len(want), Tokens: (len(want) + 3) / 4, Basis: "estimate"}) {
		t.Fatal(text, size, err)
	}
	mine.Harness = "claude"
	if again, _, err := Render("builtin:design", global, mine, other); err != nil || again != want {
		t.Fatal("not deterministic", again, err)
	}
	for i := range 40 {
		mine.Files["n"+strings.Repeat("n", i)+".md"] = "---\nkind: fact\n---\n" + strings.Repeat("é", 300)
	}
	text, size, err = Render("builtin:design", mine)
	if err != nil || size.Bytes > 4096 || size.Bytes != len(text) || size.Tokens != (size.Bytes+3)/4 || strings.Count(text, "\n") > 20 {
		t.Fatal(size, err)
	}
}
