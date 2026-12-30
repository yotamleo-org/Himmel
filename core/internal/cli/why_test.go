package cli

import (
	"errors"
	"os"
	"path/filepath"
	"testing"

	"himmel/core/internal/dispatch"
)

func TestWhyKeepsNoWordOfTheCall(t *testing.T) {
	name, call := "a-check.sh", `{"tool_input":{"command":"cat secretword notes.txt"}}`
	dispatch.Running.Store(&name)
	asked.Store(&call)
	t.Cleanup(func() { dispatch.Running.Store(nil); asked.Store(nil) })
	report := filepath.Join(t.TempDir(), "report")
	writeWhy(report, errors.New("open /some/where: secretword notes.txt\nmissing"))
	got, err := os.ReadFile(report + ".why")
	if want := "a-check.sh\nopen ... ... ... missing\n"; err != nil || string(got) != want {
		t.Fatalf("%q, %v, want %q", got, err, want)
	}
}
