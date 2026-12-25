package chain

import (
	"errors"
	"os/exec"
	"sync"
	"time"
)

const endedText = 20 * time.Millisecond

var (
	errEnding = errors.New("the program is ending")

	gate   sync.RWMutex
	live   sync.Map
	ending = make(chan struct{})
)

func begin(cmd *exec.Cmd) error {
	gate.RLock()
	defer gate.RUnlock()
	select {
	case <-ending:
		return errEnding
	default:
	}
	err := cmd.Start()
	if err == nil {
		live.Store(cmd.Process.Pid, nil)
	}
	return err
}

// Ended reports whether End was called.
func Ended() bool {
	select {
	case <-ending:
		return true
	default:
		return false
	}
}

// End kills the groups of the running checks. No check starts once it returns.
func End() {
	gate.Lock()
	defer gate.Unlock()
	select {
	case <-ending:
	default:
		close(ending)
	}
	live.Range(func(pid, _ any) bool {
		_ = killGroup(pid.(int))
		return true
	})
}
