// Package cleangit is imported by tests that make their own repositories. A git
// hook hands on variables that name the repository it runs in; with them a
// test's git commands would change that repository instead of the test's own.
package cleangit

import "os"

var names = []string{
	"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
	"GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX",
}

func init() {
	for _, name := range names {
		if err := os.Unsetenv(name); err != nil {
			panic(err)
		}
	}
}
