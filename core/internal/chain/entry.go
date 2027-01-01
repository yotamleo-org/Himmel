package chain

import (
	"errors"
	"path/filepath"
	"syscall"
	"time"
)

const (
	lastText = 100 * time.Millisecond
	lastBeat = 200 * time.Millisecond
)

// RunEntry runs one check of an entry. A child that holds the check's output
// open is waited for, and ended when the time is over: the result is then Held,
// however the check itself ended. Any other child that is left behind runs on.
func RunEntry(bash, script string, input []byte, env []string, bound time.Duration) Result {
	start := time.Now()
	timer := time.NewTimer(bound)
	defer timer.Stop()
	p, err := launch(bash, script, input, env)
	if errors.Is(err, errEnding) {
		return Result{Kind: Timeout, Reason: err.Error(), Elapsed: time.Since(start)}
	} else if err != nil {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	defer p.closePipes()

	var end syscall.WaitStatus
	known := false
	stopped, killErr, open, held := "", "", false, false
	select {
	case end = <-p.ended:
		known = true
	case <-timer.C:
		stopped = "ETIMEDOUT"
		select {
		case <-p.written:
		default:
			open = true
		}
	case <-p.out.overflow:
		stopped = "ENOBUFS"
	}
	if stopped != "" {
		killErr = killGroup(p.pid)
		select {
		case end = <-p.ended:
			known = true
		case <-time.After(lastBeat):
		}
	}
	if known {
		defer p.collect()
	}
	if known && (stopped == "" || end.Exited()) {
		held = open
		select {
		case <-p.written:
		case <-ending:
			select {
			case <-p.written:
			case <-time.After(endedText):
			}
		case <-p.out.overflow:
		case <-time.After(max(lastText, bound-time.Since(start))):
			held = true
		}
		if held {
			killErr = killGroup(p.pid)
		}
	}

	r := Result{Status: -1, Held: held}
	var over bool
	r.Stdout, r.Stderr, over = p.out.read()
	r.Elapsed = time.Since(start)
	switch {
	case !known:
	case end.Signaled():
		r.Signal, r.SignalName = end.Signal().String(), signalName(end.Signal())
	default:
		r.Status = end.ExitStatus()
	}
	classify(&r, filepath.Base(script))
	if !over && (r.Kind == Allow || r.Kind == Deny && r.EndKind == "") {
		return r
	}
	if stopped == "" {
		killErr = killGroup(p.pid)
		if !over {
			return r
		}
		stopped = "ENOBUFS"
	}
	if r.Kind == Deny {
		return r
	}
	r.Kind, r.Reason = Timeout, stopped+killErr
	return r
}
