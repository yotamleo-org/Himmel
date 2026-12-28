package integrity

import (
	"os"
	"syscall"
)

// ChangeTime is the file's change time in nanoseconds.
func ChangeTime(fi os.FileInfo) (int64, bool) {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, false
	}
	return st.Ctimespec.Nano(), true
}
