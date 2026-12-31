package integrity

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// wiredScript is a shell file named by a hook command, from the project's or
// the plugin's root.
var wiredScript = regexp.MustCompile(`(\$\{?CLAUDE_PROJECT_DIR\}?/|\$\{?CLAUDE_PLUGIN_ROOT\}?/|(?:^|[\s"'=]))((?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.sh)\b`)

func hookStrings(value any, out []string) []string {
	switch v := value.(type) {
	case string:
		out = append(out, v)
	case []any:
		for _, item := range v {
			out = hookStrings(item, out)
		}
	case map[string]any:
		for _, item := range v {
			out = hookStrings(item, out)
		}
	}
	return out
}

// launchers start the runner and are no checks.
var launchers = []string{
	"run-node.sh",
	"himmel-scope.sh",
	"phase-entry.sh",
}

// wiredChecks reads every harness's hook file and every plugin's.
func wiredChecks(t *testing.T, root string) []string {
	t.Helper()
	decode := func(path string, into any) bool {
		raw, err := os.ReadFile(path)
		if os.IsNotExist(err) {
			return false
		}
		if err == nil {
			err = json.Unmarshal(raw, into)
		}
		if err != nil {
			t.Fatalf("%s: %v", path, err)
		}
		return true
	}
	configs, err := filepath.Glob(filepath.Join(root, "marketplace", "plugins", "*", "hooks", "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	harnesses, err := filepath.Glob(filepath.Join(root, "scripts", "harnesses", "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range harnesses {
		var h struct {
			HookConfig any `json:"hook_config"`
		}
		decode(path, &h)
		if rel, ok := h.HookConfig.(string); ok && filepath.Ext(rel) == ".json" {
			configs = append(configs, filepath.Join(root, rel))
		}
	}
	var out []string
	for _, path := range configs {
		var doc struct {
			Hooks any `json:"hooks"`
		}
		if !decode(path, &doc) {
			continue
		}
		plugin := filepath.Dir(filepath.Dir(path))
		for _, command := range hookStrings(doc.Hooks, nil) {
			for _, m := range wiredScript.FindAllStringSubmatch(command, -1) {
				for _, base := range []string{root, plugin} {
					if file := filepath.Join(base, m[2]); isFile(file) && !slices.Contains(out, file) && !slices.Contains(launchers, filepath.Base(file)) {
						out = append(out, file)
					}
				}
			}
		}
	}
	slices.Sort(out)
	return out
}

// Every wired check, and all it sources, is read without an unresolved source
// statement. A script that brings one would hand each of its chains back to
// today's command.
func TestWiredChecksAreRead(t *testing.T) {
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	wired := wiredChecks(t, root)
	if len(wired) < 30 {
		t.Fatalf("only %d wired checks found", len(wired))
	}
	for _, dir := range []string{"scripts/hooks/", "marketplace/plugins/himmel-ops/", "marketplace/plugins/himmel-guard/"} {
		if !slices.ContainsFunc(wired, func(file string) bool { return strings.HasPrefix(file, filepath.Join(root, dir)+"/") }) {
			t.Errorf("no wired check found in %s", dir)
		}
	}
	queue, seen, hit := slices.Clone(wired), map[string]bool{}, 0
	for len(queue) > 0 {
		file := queue[0]
		queue = queue[1:]
		if seen[file] {
			continue
		}
		seen[file] = true
		cl, err := SourcedClosure(file, root)
		if err != nil {
			t.Fatal(err)
		}
		for _, line := range slices.Concat(cl.Unresolved, cl.Further) {
			hit++
			t.Errorf("%s: unresolved source statement: %s", file, line)
		}
		queue = append(queue, cl.Libs...)
	}
	t.Logf("wired checks %d, scripts read %d, unresolved statements %d", len(wired), len(seen), hit)
}
