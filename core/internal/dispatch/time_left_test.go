package dispatch

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

// The wrapper and the program hold the events before a call apart. This test
// goes when the wrapper goes.
func TestTimedEventsAreTheWrappersPinnedEvents(t *testing.T) {
	path := filepath.Join("..", "..", "..", filepath.FromSlash(wrapperRel))
	if absent(path) {
		path = filepath.Join("testdata", "phase-entry.sh")
		t.Logf("no %s here, its line is taken from %s", wrapperRel, path)
	}
	body, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	lines := regexp.MustCompile(`(?m)^pinned_events=.*$`).FindAllString(string(body), -1)
	if want := "pinned_events='" + timedEvents + "'"; len(lines) != 1 || lines[0] != want {
		t.Errorf("%s holds %q, the program %q", path, lines, want)
	}
}
