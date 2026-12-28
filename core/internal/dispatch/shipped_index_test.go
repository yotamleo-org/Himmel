// Promise: every index the generator has written into the checkout is one the
// program can read; an unreadable one sends every call of its entry back to
// today's command.
package dispatch

import (
	"os"
	"path/filepath"
	"testing"
)

func TestShippedIndexesAreRead(t *testing.T) {
	paths, err := filepath.Glob(filepath.Join("..", "..", "..", "scripts", "himmel", "phase", "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(paths) == 0 {
		t.Fatal("the checkout holds no index")
	}
	for _, path := range paths {
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := DecodeIndex(raw); err != nil {
			t.Errorf("%s: %v", filepath.Base(path), err)
		}
	}
}
