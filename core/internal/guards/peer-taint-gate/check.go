// Package peergate answers only on a computer without a peer bridge, where the
// script ends before it reads the call. With a bridge the script decides.
package peergate

import (
	"os"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

// Check looks for the two folders of the bridge, as the script does first.
func Check(input guards.Input) (guards.Decision, error) {
	home, _ := shell.Lookup(input.Env, "HOME")
	if home != "" && !strings.HasPrefix(home, "/") {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	for _, folder := range []string{"/.himmel/peer-bridge", "/.config/himmel/peer-bridge"} {
		if _, err := os.Stat(home + folder); !os.IsNotExist(err) {
			return guards.Decision{}, guards.ErrNoAnswer
		}
	}
	return guards.Decision{}, nil
}
