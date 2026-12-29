package keyring

import (
	"context"
	"go/parser"
	"go/token"
	"io/fs"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestTestRunStartsNoKeyringTool(t *testing.T) {
	original := start
	t.Cleanup(func() { start = original })
	calls := 0
	start = func(ctx context.Context, _ string, _ ...string) *exec.Cmd {
		calls++
		return original(ctx, "/bin/cat")
	}
	for _, path := range []string{"/usr/bin/secret-tool", "/usr/bin/security"} {
		if _, _, status := execute(t.Context(), path, nil, nil); status != -1 || calls != 0 {
			t.Fatal("a test run started", path, status, calls)
		}
	}
	execute(t.Context(), "/bin/cat", nil, nil)
	if calls != 1 {
		t.Fatal("another program did not start", calls)
	}
}

func TestNoProgramImportsThisPackage(t *testing.T) {
	err := filepath.WalkDir("../..", func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return err
		}
		file, err := parser.ParseFile(token.NewFileSet(), path, nil, parser.ImportsOnly)
		if err != nil {
			return err
		}
		for _, imported := range file.Imports {
			if strings.HasSuffix(strings.Trim(imported.Path.Value, `"`), "/internal/keyring") {
				t.Error(path, "imports the keyring package: it must first bring the refusal for a made-up HOME, a temporary root and the two test settings on storing and deleting, and decide about reading")
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
