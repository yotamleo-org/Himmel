package integrity

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	firstCheck  = "scripts/hooks/first.sh"
	secondCheck = "scripts/hooks/second.sh"
	sharedLib   = "scripts/hooks/lib/shared.sh"
	innerLib    = "scripts/hooks/lib/inner.sh"
	sharedData  = "scripts/guardrails/guards.json"
)

// twoChecks is a project whose two checks read in the same files.
func twoChecks(t *testing.T) (dir, records string, files map[string]string) {
	t.Helper()
	const here = "HERE=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"\n"
	files = map[string]string{
		firstCheck:  here + ". \"$HERE/lib/shared.sh\"\n",
		secondCheck: here + "echo second\n. \"$HERE/lib/shared.sh\"\n",
		sharedLib:   here + ". \"$HERE/inner.sh\"\n",
		innerLib:    "part=1\n",
		sharedData:  "{}\n",
	}
	dir, records = t.TempDir(), t.TempDir()
	pins := map[string]string{}
	for rel, body := range files {
		put(t, filepath.Join(dir, rel), body)
		pins[rel] = GitBlobSHA1([]byte(body))
	}
	raw, err := json.Marshal(map[string]any{"pins": pins})
	if err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(records, "s.json"), string(raw))
	return dir, records, files
}

func settle() { time.Sleep(settled + settled/10) }

func TestRunReadsAFileOnce(t *testing.T) {
	dir, records, _ := twoChecks(t)
	settle()
	s, err := OpenSessionRecord(records, dir, "s")
	if err != nil {
		t.Fatal(err)
	}
	read := map[string]*byte{}
	for _, check := range []string{firstCheck, secondCheck} {
		files, err := s.VerifyCheck(filepath.Join(dir, check))
		if err != nil {
			t.Fatal(err)
		}
		if len(files) != 4 {
			t.Errorf("%s: %d files, want 4", check, len(files))
		}
		for _, id := range files {
			if was := read[id.Path]; was != nil && was != &id.body[0] {
				t.Errorf("%s was read again for %s", filepath.Base(id.Path), check)
			}
			read[id.Path] = &id.body[0]
		}
	}
}

// A file changes between two checks of one run. The runner and the program
// judge the second check alike.
func TestChangeWithinARunAsTheRunner(t *testing.T) {
	if _, err := exec.LookPath("node"); err != nil {
		t.Skip("needs node on PATH")
	}
	runner, err := filepath.Abs(filepath.Join("..", "..", "..", "scripts", "hooks", "hook-integrity.js"))
	if err != nil {
		t.Fatal(err)
	}
	const gone = "\x00"
	type edit struct{ Rel, Body string }
	type trial struct {
		name         string
		ok           bool
		edits        []edit
		dir, records string
	}
	_, _, files := twoChecks(t)
	other := func(rel string) string { return strings.Replace(files[rel], "\n", " \n", 1) }
	trials := []*trial{
		{name: "nothing", ok: true},
		{name: "a shared file", edits: []edit{{sharedLib, other(sharedLib)}}},
		{name: "a shared file, same size", edits: []edit{{innerLib, "part=2\n"}}},
		{name: "a shared file, and back", ok: true, edits: []edit{{innerLib, "part=2\n"}, {innerLib, files[innerLib]}}},
		{name: "a shared file made anew", ok: true, edits: []edit{{innerLib, gone}, {innerLib, files[innerLib]}}},
		{name: "a shared file is gone", edits: []edit{{sharedLib, gone}}},
		{name: "a file of a shared file is gone", edits: []edit{{innerLib, gone}}},
		{name: "a shared file finds one more", edits: []edit{{"inner.sh", "part=3\n"}}},
		{name: "the second check", edits: []edit{{secondCheck, "exit 0\n"}}},
		{name: "the first check", ok: true, edits: []edit{{firstCheck, "exit 0\n"}}},
		{name: "guard data", edits: []edit{{sharedData, "[]\n"}}},
	}
	for _, c := range trials {
		c.dir, c.records, _ = twoChecks(t)
	}
	settle()
	const driver = `const [lib, dir, first, second, edits] = process.argv.slice(1);
const fs = require("fs"), path = require("path"), h = require(lib), cache = new Map();
const before = h.verifyProjectHookIntegrity(path.join(dir, first), "s", cache).ok;
for (const { Rel, Body } of JSON.parse(edits) || []) {
  if (Body === "\0") fs.unlinkSync(path.join(dir, Rel));
  else fs.writeFileSync(path.join(dir, Rel), Body);
}
process.stdout.write(before + " " + h.verifyProjectHookIntegrity(path.join(dir, second), "s", cache).ok);`
	for _, c := range trials {
		t.Run(c.name, func(t *testing.T) {
			s, err := OpenSessionRecord(c.records, c.dir, "s")
			if err != nil {
				t.Fatal(err)
			}
			if _, firstErr := s.VerifyCheck(filepath.Join(c.dir, firstCheck)); firstErr != nil {
				t.Fatal(firstErr)
			}
			for _, e := range c.edits {
				path := filepath.Join(c.dir, e.Rel)
				if e.Body != gone {
					put(t, path, e.Body)
				} else if rmErr := os.Remove(path); rmErr != nil {
					t.Fatal(rmErr)
				}
			}
			_, err = s.VerifyCheck(filepath.Join(c.dir, secondCheck))

			dir, records, _ := twoChecks(t)
			edits, jsonErr := json.Marshal(c.edits)
			if jsonErr != nil {
				t.Fatal(jsonErr)
			}
			cmd := exec.Command("node", "-e", driver, runner, dir, firstCheck, secondCheck, string(edits))
			cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + t.TempDir(), "CLAUDE_PROJECT_DIR=" + dir, "HIMMEL_HOOK_INTEGRITY_DIR=" + records}
			out, nodeErr := cmd.CombinedOutput()
			if nodeErr != nil {
				t.Fatalf("%v %s", nodeErr, out)
			}
			want := "true false"
			if c.ok {
				want = "true true"
			}
			if string(out) != want || (err == nil) != c.ok {
				t.Errorf("runner %q, program %v, want %q", out, err, want)
			}
		})
	}
}

// A refusal over guard data lasts only as long as the data differs.
func TestGuardDataPutRightIsReadAgain(t *testing.T) {
	dir, records, files := twoChecks(t)
	s, err := OpenSessionRecord(records, dir, "s")
	if err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(dir, sharedData), "[]\n")
	if _, err := s.VerifyCheck(filepath.Join(dir, firstCheck)); err == nil {
		t.Fatal("changed guard data passed")
	}
	put(t, filepath.Join(dir, sharedData), files[sharedData])
	if _, err := s.VerifyCheck(filepath.Join(dir, secondCheck)); err != nil {
		t.Errorf("guard data put right: %v", err)
	}
}
