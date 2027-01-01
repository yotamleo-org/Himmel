// Package approvalgrant answers for approval-grant-check.sh when no grant
// marker can exist. Bash handles possible grants and calls the spending helper.
package approvalgrant

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

var markerName = regexp.MustCompile(`^[0-9a-f]{64}\.`)

// Check leaves relative marker paths for the filesystem to resolve, as Bash does.
func Check(input guards.Input) (guards.Decision, error) {
	marks, _ := shell.Lookup(input.Env, "AFK_GRANT_DIR")
	if marks == "" {
		marks = "/var/lib/himmel/afk-grants"
	}
	if !filepath.IsAbs(marks) {
		marks = input.Dir + "/" + marks
	}
	info, err := os.Stat(marks)
	if errors.Is(err, fs.ErrNotExist) {
		return guards.Decision{}, nil
	}
	if err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if !info.IsDir() {
		return guards.Decision{}, nil
	}

	entries, err := os.ReadDir(marks)
	if err != nil {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	for _, entry := range entries {
		if markerName.MatchString(entry.Name()) {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	return guards.Decision{}, nil
}
