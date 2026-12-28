package cli

import (
	"fmt"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"himmel/core/internal/chain"
)

const (
	decidesWithin = 80 * time.Millisecond
	writesWithin  = 130 * time.Millisecond
	faultWithin   = 20 * time.Millisecond
)

// Ending is the program's end by a signal. The zero value never ends.
type Ending struct {
	by   atomic.Value
	at   time.Time
	done chan struct{}
}

// EndOnSignal ends the running checks at the first TERM, INT or HUP.
func EndOnSignal() *Ending {
	e := &Ending{done: make(chan struct{})}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	go func() {
		s := <-signals
		e.at = time.Now()
		e.by.Store(s.String())
		chain.End()
		close(e.done)
	}()
	return e
}

func (e *Ending) cause(err error) error {
	if by := e.by.Load(); by != nil {
		return fmt.Errorf("ended by a signal: %s", by)
	}
	return err
}

// await returns false when a signal came and c gave nothing within limit of it.
func await[T any](e *Ending, c <-chan T, limit time.Duration) (v T, ok bool) {
	select {
	case v = <-c:
		return v, true
	case <-e.done:
	}
	select {
	case v = <-c:
		return v, true
	case <-time.After(time.Until(e.at.Add(limit))):
		return v, false
	}
}
