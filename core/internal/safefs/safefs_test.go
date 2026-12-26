package safefs

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

func TestRefuseLinksAndPipes(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "control")
	if err := Publish(file, []byte("trusted"), 0o400); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(t.TempDir(), "parent")
	if err := os.Symlink(dir, alias); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "leaf")
	if err := os.Symlink(file, link); err != nil {
		t.Fatal(err)
	}
	pipe := filepath.Join(dir, "pipe")
	if err := syscall.Mkfifo(pipe, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{link, filepath.Join(alias, "control"), pipe} {
		if _, err := ReadPath(path); err == nil {
			t.Errorf("accepted %s", path)
		}
	}
}
