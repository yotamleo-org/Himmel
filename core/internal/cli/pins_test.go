package cli

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"himmel/core/internal/integrity"
)

const (
	pinPath     = "scripts/hooks/lib/phase-pin.sh"
	wrapperPath = "scripts/himmel/phase-entry.sh"
)

func pinHead(t *testing.T, wrapper string) string {
	t.Helper()
	return fmt.Sprintf("# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%064d\nexport PHASE_PIN_WRAPPER=%s\n", 0, digest(t, wrapper))
}

func pinLine(t *testing.T, index string) string {
	t.Helper()
	base := strings.TrimSuffix(index, ".json")
	return fmt.Sprintf("export PHASE_PIN_ENTRY='%s %s %s'\n", filepath.Base(base), digest(t, index), digest(t, base+".checks"))
}

// pin gives an index its list, and pins it beside the others of this trial.
func (tr *trial) pin(index string, checks []string) {
	tr.t.Helper()
	list := ""
	for _, c := range checks {
		var m struct {
			Script string `json:"script"`
		}
		if err := json.Unmarshal([]byte(c), &m); err != nil {
			tr.t.Fatal(err)
		}
		list += filepath.Base(m.Script) + "\n"
	}
	tr.write(strings.TrimSuffix(index, ".json")+".checks", list)
	wrapper := filepath.Join(tr.dir, wrapperPath)
	tr.write(wrapper, "exit 0\n")
	if !slices.Contains(tr.pinned, index) {
		tr.pinned = append(tr.pinned, index)
		slices.Sort(tr.pinned)
	}
	body := pinHead(tr.t, wrapper)
	for _, path := range tr.pinned {
		body += pinLine(tr.t, path)
	}
	tr.write(filepath.Join(tr.dir, pinPath), body)
	tr.vouch(pinPath)
}

// vouch puts files as they are now into today's session record. A trial
// without a record gets one that holds every file below scripts/.
func (tr *trial) vouch(rels ...string) {
	tr.t.Helper()
	path := filepath.Join(tr.home, ".claude", "himmel", "hook-integrity", "s1.json")
	record := map[string]any{}
	raw, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(raw, &record)
	} else {
		record["pins"] = map[string]any{}
		err = filepath.WalkDir(filepath.Join(tr.dir, "scripts"), func(p string, d fs.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() {
				rels = append(rels, strings.TrimPrefix(p, tr.dir+"/"))
			}
			return err
		})
	}
	if err != nil {
		tr.t.Fatal(err)
	}
	for _, rel := range rels {
		body, err := os.ReadFile(filepath.Join(tr.dir, rel))
		if err != nil {
			tr.t.Fatal(err)
		}
		record["pins"].(map[string]any)[rel] = integrity.GitBlobSHA1(body)
	}
	if raw, err = json.Marshal(record); err != nil {
		tr.t.Fatal(err)
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		tr.t.Fatal(err)
	}
	tr.write(path, string(raw))
}
