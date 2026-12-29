package dispatch

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"syscall"

	"himmel/core/internal/guards"
)

const (
	answeredInGo = "go"
	handedToBash = "bash"
)

func portCounter(env []string, base, how string) string {
	home := envValue(env, "HOME")
	if home == "" {
		return ""
	}
	return filepath.Join(home, ".himmel", "log", "ported", base+"."+how)
}

// countPorted adds one byte to the check's counter, so that its size is the
// count and calls at the same moment lose nothing. A count that can't be
// written changes no answer.
func countPorted(env []string, base, how string) {
	path := portCounter(env, base, how)
	if path == "" || os.MkdirAll(filepath.Dir(path), 0o700) != nil {
		return
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0o600)
	if err != nil {
		return
	}
	_, _ = f.WriteString(".")
	_ = f.Close()
}

// PortedState prints for each ported check how often it answered in Go and how
// often its bash file ran in the program instead.
func PortedState(env []string, out io.Writer) error {
	_, names := guards.Ported()
	for _, name := range names {
		var count [2]int64
		for i, how := range []string{answeredInGo, handedToBash} {
			if st, err := os.Stat(portCounter(env, name, how)); err == nil {
				count[i] = st.Size()
			}
		}
		if _, err := fmt.Fprintf(out, "%s: answered in Go %d, handed to bash %d\n", name, count[0], count[1]); err != nil {
			return err
		}
	}
	return nil
}
