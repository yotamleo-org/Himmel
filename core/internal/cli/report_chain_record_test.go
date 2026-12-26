package cli

import (
	"os"
	"path/filepath"
	"testing"
)

func TestReportChainUsesTheSessionRecord(t *testing.T) {
	const sources = "HERE=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"\n. \"$HERE/lib/part.sh\"\nexit 0\n"
	names := []string{"one", "sources", "last"}
	p := newPinned(t, map[string]string{"one": "exit 0\n", "sources": sources, "last": "exit 0\n", "lib/part": "part=1\n"}, names)
	allowed := func(label string) {
		t.Helper()
		p.want(label, p.run("PreToolUse", p.index), 0, "ran one.sh", "ran sources.sh", "ran last.sh", "allow")
	}
	allowed("unchanged")
	registry := filepath.Join(p.dir, "scripts", "guardrails", "guards.json")
	for _, c := range []struct{ label, path string }{
		{"the first check", p.script("one")},
		{"the second check", p.script("sources")},
		{"the last check", p.script("last")},
		{"a file a check reads in", p.script("lib/part")},
		{"guard data", registry},
	} {
		body, err := os.ReadFile(c.path)
		if err != nil {
			t.Fatal(err)
		}
		p.write(c.path, string(body)+"\n")
		p.undecided(c.label+" changed", filepath.Base(c.path)+" differs from the session record")
		p.write(c.path, string(body))
	}
	part := p.script("lib/part")
	if err := os.Rename(part, part+".old"); err != nil {
		t.Fatal(err)
	}
	p.undecided("a file a check reads in is gone", "unresolved source")
	if err := os.Rename(part+".old", part); err != nil {
		t.Fatal(err)
	}
	extra := filepath.Join(p.dir, "scripts", "harnesses", "extra.json")
	p.write(extra, "{}")
	p.undecided("new guard data", "extra.json is not in the session record")
	if err := os.Remove(extra); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(p.script("last")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("one.sh", p.script("last")); err != nil {
		t.Fatal(err)
	}
	p.undecided("a check that is a link to another one", "last.sh")
}
