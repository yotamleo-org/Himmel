// Package peermark answers only for a call that cannot carry a peer marker, or
// on a computer that could not verify one. The script verifies and marks.
package peermark

import (
	"bytes"
	"os"
	"strings"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

// Check reads the raw payload, as the script's prefilter does.
func Check(input guards.Input) (guards.Decision, error) {
	home, _ := shell.Lookup(input.Env, "HOME")
	if bytes.IndexByte(input.Payload, 0) >= 0 || (home != "" && !strings.HasPrefix(home, "/")) {
		return guards.Decision{}, guards.ErrNoAnswer
	}
	if info, err := os.Stat(home + "/.himmel/peer-bridge"); err != nil || !info.IsDir() {
		return guards.Decision{}, nil
	}
	if !bytes.Contains(input.Payload, []byte("<<<PEER-UNTRUSTED")) {
		return guards.Decision{}, nil
	}
	if info, err := os.Stat(home + "/.config/himmel/peer-bridge/hmac.key"); err != nil || !info.Mode().IsRegular() {
		return guards.Decision{}, nil
	}
	return guards.Decision{}, guards.ErrNoAnswer
}
