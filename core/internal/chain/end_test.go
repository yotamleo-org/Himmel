package chain

import (
	"context"
	"errors"
	"os"
	"sync"
	"syscall"
	"testing"
	"time"
)

// signals notes each number whose group is signalled, and whether the system
// could have given that number to somebody else by then.
type signals struct {
	mu   sync.Mutex
	pids []int
	free int
}

func watchSignals(t *testing.T) *signals {
	t.Helper()
	s := &signals{}
	kill = func(pid int, sig syscall.Signal) error {
		s.mu.Lock()
		defer s.mu.Unlock()
		s.pids = append(s.pids, -pid)
		if errors.Is(syscall.Kill(-pid, 0), syscall.ESRCH) {
			s.free++
		}
		return syscall.Kill(pid, sig)
	}
	t.Cleanup(func() {
		kill = syscall.Kill
		ending = make(chan struct{})
	})
	return s
}

func numbersLeft() (pids []int) {
	live.Range(func(pid, _ any) bool {
		pids = append(pids, pid.(int))
		return true
	})
	return pids
}

// Two checks that end by themselves, and in every round the end of the program
// at another moment, from before the first check to after the second.
func TestEndAmongShortChecksSignalsOnlyOurOwnNumbers(t *testing.T) {
	const rounds = 200
	b := bash(t)
	for _, body := range []string{"exit 0\n", "set -m\nsleep 0.05 &\nexit 0\n"} {
		first, second := script(t, "first.sh", body), script(t, "second.sh", body)
		both := func() {
			RunEntry(b, first, nil, os.Environ(), 5*time.Second)
			RunEntry(b, second, nil, os.Environ(), 5*time.Second)
		}
		watchSignals(t)
		ending = make(chan struct{})
		start := time.Now()
		for range 5 {
			both()
		}
		span := time.Since(start) / 5
		sent, free := 0, 0
		for i := range rounds {
			s := watchSignals(t)
			ending = make(chan struct{})
			done := make(chan struct{})
			go func() {
				defer close(done)
				both()
			}()
			time.Sleep(span * time.Duration(i) / rounds * 11 / 10)
			End()
			<-done
			sent, free = sent+len(s.pids), free+s.free
			if left := numbersLeft(); len(left) != 0 {
				t.Errorf("%q: %v are still held for running", body, left)
			}
		}
		t.Logf("%q: %d rounds, %d signals, %d of them to a number given back", body, rounds, sent, free)
		if sent == 0 || free > 0 {
			t.Errorf("%q: %d signals, %d of them to a number given back", body, sent, free)
		}
	}
}

func TestOnlyOurOwnNumbersAreSignalled(t *testing.T) {
	b := bash(t)
	const apart = "set -m\nsleep 3 &\n"
	for name, run := range map[string]func(string, time.Duration) Result{
		"Run": func(p string, bound time.Duration) Result {
			return Run(context.Background(), b, p, nil, os.Environ(), bound)
		},
		"RunEntry": func(p string, bound time.Duration) Result {
			return RunEntry(b, p, nil, os.Environ(), bound)
		},
	} {
		for _, body := range []string{"exit 3", "kill -9 $$", apart + "exit 0", apart + "exit 3", "sleep 5"} {
			s := watchSignals(t)
			run(script(t, "m.sh", body), 700*time.Millisecond)
			if len(s.pids) == 0 || s.free > 0 {
				t.Errorf("%s, %q: %d signals, %d of them to a number given back", name, body, len(s.pids), s.free)
			}
			if left := numbersLeft(); len(left) != 0 {
				t.Errorf("%s, %q: %v are still held for running", name, body, left)
			}
		}
	}
}
